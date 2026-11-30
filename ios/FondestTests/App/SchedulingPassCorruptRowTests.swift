import Foundation
import GRDB
import Testing
@testable import Fondest

/// Corrupt stored rows (TF-07c, §9a "Corrupt rows"): the pass reads one
/// `fetchSchedule()` snapshot, which drops what it can't decode, and
/// follows that. One bad row never stops scheduling for everyone else.
///
/// These tests plant undecodable rows below the repository seam, which needs
/// raw SQL, so this file imports GRDB outside `Data/`.
struct SchedulingPassCorruptRowTests {

    private struct World {
        let queue: DatabaseQueue
        let repositories: GRDBRepositories
        let clock: MutableClock
        let pass: SchedulingPass

        init(notifications: ScriptedNotifications? = nil) async throws {
            queue = try DatabaseFactory.makeInMemoryDatabase()
            repositories = GRDBRepositories(dbQueue: queue)
            try await repositories.window.saveGlobal(PassFixture.eveningWindow())
            let clock = MutableClock(PassFixture.at("2026-06-10 10:00"))
            self.clock = clock
            pass = SchedulingPass(
                reminders: repositories.reminders,
                contacts: repositories.contacts,
                interactions: repositories.interactions,
                window: repositories.window,
                occasions: { _ in [] },
                notifications: notifications,
                clock: { clock.now() })
        }

        func addContact(_ number: Int, tracked: Bool = true) async throws -> Contact {
            let contact = Contact(
                id: try contractUUID(7_100 + number), systemContactRef: "pass-corrupt-\(number)",
                displayName: "Corrupt \(number)", tracked: tracked, cadenceDays: 7,
                lastInteractedAt: PassFixture.at("2026-05-01 10:00"))
            try await repositories.contacts.upsert(contact)
            return contact
        }

        /// A pending row whose `kind` no `ReminderKind` decodes.
        func insertUndecodableRow(for contact: Contact, id: UUID) async throws {
            try await queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO ScheduledReminder
                            (id, contactId, kind, scheduledFor, osNotificationId, state)
                        VALUES (?, ?, 'not-a-kind', 1800000200, 'corrupt-row', 'pending')
                        """,
                    arguments: [id.uuidString, contact.id.uuidString])
            }
        }
    }

    /// The pass follows the snapshot's drop policy: an undecodable contact is
    /// invisible to it, and its pending row is left as stored, neither
    /// rewritten nor cancelled.
    @Test("An undecodable contact does not stop the run and keeps its stored row")
    func corruptContactDoesNotStopTheRun() async throws {
        let world = try await World()
        let corrupt = try await world.addContact(1)
        let healthy = try await world.addContact(2)
        let storedRow = ScheduledReminder(
            contactId: corrupt.id, kind: .cadence, scheduledFor: PassFixture.at("2026-06-30 18:00"),
            osNotificationId: "contact-\(corrupt.id.uuidString)-cadence")
        try await world.repositories.reminders.upsert(storedRow)
        try await world.queue.write { db in
            try db.execute(
                sql: "UPDATE Contact SET phonesJson = ? WHERE id = ?",
                arguments: ["null", corrupt.id.uuidString])
        }

        try await world.pass.runFull()

        let healthyRow = try await world.repositories.reminders.fetchPending(forContact: healthy.id).first
        #expect(healthyRow?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await world.repositories.reminders.fetchPending(forContact: corrupt.id) == [storedRow])
    }

    /// The sync re-reads the snapshot, which drops the undecodable row, so the good contacts are still
    /// scheduled (§9a "Corrupt rows"). Both share the 18:00 slot, so they get one digest.
    @Test("An undecodable pending row does not stop the requests for everyone else")
    func corruptPendingRowStillSchedulesOthers() async throws {
        let notifications = ScriptedNotifications(status: .authorized, clock: { PassFixture.at("2026-06-10 10:00") })
        let world = try await World(notifications: notifications)
        let first = try await world.addContact(1)
        _ = try await world.addContact(2)
        try await world.insertUndecodableRow(for: first, id: try contractUUID(7_191))

        try await world.pass.runFull()

        #expect(await notifications.pendingRequests().map(\.body) == ["Corrupt 1 and Corrupt 2 are overdue."])
    }

    /// `fetchAllPending()` fails while any pending row is undecodable, so the
    /// orphan sweep that depends on it is skipped, and the run still
    /// completes and schedules everyone else. Once the bad row is gone the
    /// sweep resumes and cancels the orphan.
    @Test("An undecodable reminder row skips the orphan sweep but not the run")
    func corruptReminderRowSkipsOnlyTheOrphanSweep() async throws {
        let world = try await World()
        let healthy = try await world.addContact(1)
        let orphan = try await world.addContact(2)
        try await world.pass.runFull()
        #expect(try await world.repositories.reminders.fetchPending(forContact: orphan.id).count == 1)
        var untracked = orphan
        untracked.tracked = false
        try await world.repositories.contacts.upsert(untracked)
        let badRowID = try contractUUID(7_190)
        try await world.insertUndecodableRow(for: healthy, id: badRowID)
        let fresh = try await world.addContact(3)

        try await world.pass.runFull()

        #expect(try await world.repositories.reminders.fetchPending(forContact: fresh.id).count == 1,
                "scheduling still ran for a contact added after the bad row")
        #expect(try await world.queue.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM ScheduledReminder WHERE contactId = ? AND state = 'pending'",
                arguments: [orphan.id.uuidString])
        } == 1, "the orphan's row is still pending while the sweep is skipped")

        try await world.queue.write { db in
            try db.execute(sql: "DELETE FROM ScheduledReminder WHERE id = ?", arguments: [badRowID.uuidString])
        }
        try await world.pass.runFull()
        #expect(try await world.repositories.reminders.fetchPending(forContact: orphan.id).isEmpty)
    }

    /// The pass replaces an undecodable row only at an id it writes. The
    /// cadence id is one, so the bad row there is overwritten by the upsert.
    @Test("An undecodable row at the cadence id is replaced by the pass's own row")
    func undecodableRowAtTheCadenceIdIsReplaced() async throws {
        let world = try await World()
        let contact = try await world.addContact(1)
        let cadenceID = SchedulingPass.reminderID(contactId: contact.id, kind: .cadence)
        try await world.insertUndecodableRow(for: contact, id: cadenceID)

        try await world.pass.runFull()

        let pending = try await world.repositories.reminders.fetchPending(forContact: contact.id)
        #expect(pending.map(\.id) == [cadenceID])
        #expect(pending.first?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
    }

    /// The screens read the snapshot, which drops only the undecodable row
    /// (§9a "Corrupt rows"). A stays snoozed off Overdue and keeps its
    /// snoozed row in Upcoming, and B's birthday still shows. GRDB only: the
    /// mock can't hold an undecodable row. The old code read
    /// `fetchAllPending()`, which throws over any undecodable pending row, so
    /// Overdue lost every snooze (A listed) and Upcoming lost every occasion.
    @Test("An undecodable pending row keeps every other snooze and occasion on screen")
    @MainActor
    func corruptPendingRowKeepsOtherSnoozesAndOccasions() async throws {
        let world = try await World()
        let snoozed = try await world.addContact(1)
        let withBirthday = try await world.addContact(2)
        let snoozeSlot = PassFixture.at("2026-06-17 18:00")
        try await world.repositories.reminders.upsert(ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: snoozed.id, kind: .cadence),
            contactId: snoozed.id, kind: .cadence, scheduledFor: snoozeSlot,
            osNotificationId: "contact-\(snoozed.id.uuidString)-cadence",
            snoozedUntil: snoozeSlot))
        let birthday = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: withBirthday.id, kind: .birthday),
            contactId: withBirthday.id, kind: .birthday, scheduledFor: PassFixture.at("2026-06-12 09:00"),
            osNotificationId: "contact-\(withBirthday.id.uuidString)-birthday")
        try await world.repositories.reminders.upsert(birthday)
        try await world.insertUndecodableRow(for: withBirthday, id: try contractUUID(7_192))
        let now = world.clock.now()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: PassFixture.zone) ?? .gmt

        let overdue = OverdueViewModel(
            contacts: world.repositories.contacts, reminders: world.repositories.reminders,
            scheduler: world.pass, clock: { now }, calendar: calendar)
        await overdue.load()
        let upcoming = UpcomingViewModel(
            contacts: world.repositories.contacts, reminders: world.repositories.reminders,
            scheduler: world.pass, window: PassFixture.eveningWindow(), clock: { now })
        await upcoming.load()

        #expect(overdue.loadState == .loaded)
        #expect(!overdue.rows.contains { $0.contactId == snoozed.id })
        #expect(overdue.rows.contains { $0.contactId == withBirthday.id })
        let rows = upcoming.groups.flatMap(\.rows)
        #expect(upcoming.loadState == .loaded)
        #expect(rows.contains { $0.id.reminderId == birthday.id })
        #expect(rows.first { $0.contactId == snoozed.id }?.scheduledFor == snoozeSlot)
    }

    /// Contact Detail reads its snooze from the snapshot, which drops only the
    /// undecodable row (§9a "Corrupt rows"). The old read was
    /// `fetchPending(forContact:)`, which throws over that row, so the snooze
    /// read nil and the snoozed contact read overdue.
    @Test("An undecodable row next to a snooze keeps Contact Detail snoozed")
    @MainActor
    func corruptRowKeepsContactDetailSnoozed() async throws {
        let world = try await World()
        let contact = try await world.addContact(1)
        #expect(try await world.pass.snooze(contactId: contact.id))
        let slot = try #require(try await world.repositories.reminders.fetchSchedule().reminders
            .first { $0.contactId == contact.id }?.scheduledFor)
        try await world.insertUndecodableRow(for: contact, id: try contractUUID(7_193))
        let now = world.clock.now()

        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: world.repositories.contacts,
            interactionsRepo: world.repositories.interactions,
            scheduler: world.pass,
            clock: { now })
        await viewModel.load()

        #expect(viewModel.contact != nil)
        #expect(viewModel.pendingSnoozeDate == slot)
        #expect(viewModel.nextReminderDate == slot)
        #expect(viewModel.overdueSummary.isOverdue == false)
    }
}
