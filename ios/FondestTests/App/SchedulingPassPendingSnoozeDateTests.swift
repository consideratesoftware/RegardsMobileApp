import Foundation
import Testing
@testable import Regards

/// `SchedulingPass.pendingSnoozeDate` and `nextReminderDate` coverage, split out of
/// `SchedulingPassTests` when that struct crossed SwiftLint's 300-line type
/// body limit (staged review round 12) — the same reason
/// `SchedulingPassCaughtUpTests` split out before it. Shares that file's
/// (and `RepositoriesTests.swift`'s) `RepositoryContractBackend` /
/// `contractContact` / `contractUUID` helpers.
struct SchedulingPassPendingSnoozeDateTests {

    /// `pendingSnoozeDate` used to resolve with `.first` over
    /// `fetchPending`'s result, which orders by `scheduledFor` ascending —
    /// picking the *earliest* pending cadence row, not the one that
    /// actually governs. `SchedulingPass.snooze` itself only ever keeps one
    /// cadence row per contact (the deterministic `reminderID(contactId:kind:)`), but
    /// `SchedulingPassCaughtUpTests.caughtUpSweepsANonCanonicalCadenceRow`
    /// already shows a second, non-canonical cadence row can reach the table
    /// and stays pending until a Caught up sweeps it — so this is reachable,
    /// not hypothetical. Fixed to `.map(\.scheduledFor).max()`, matching
    /// `OverdueViewModel.makeOverdueRow`/`UpcomingViewModel.buildRows`'s own
    /// `max($0, $1)` tie-break for the identical shape. This test writes
    /// the *earlier* row first and the later one second, specifically so a
    /// naive "whichever the array lists last" reading would also get this
    /// right by accident — only `.first` (the original bug) or a real
    /// `max()` are actually discriminated against fetch order here.
    @Test(
        "pendingSnoozeDate resolves to the later of two pending cadence rows, not the first fetched",
        arguments: RepositoryContractBackend.allCases
    )
    func pendingSnoozeDateResolvesToLaterRow(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let contact = contractContact(id: try contractUUID(521), suffix: "pending-snooze-tiebreak", tracked: true)
        try await repositories.contacts.upsert(contact)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduler = SchedulingPass(
            reminders: repositories.reminders,
            contacts: repositories.contacts,
            interactions: repositories.interactions,
            window: repositories.window,
            occasions: { _ in [] },
            clock: { now }
        )
        let laterDate = now.addingTimeInterval(14 * 86_400)

        try await scheduler.snooze(contactId: contact.id) // the canonical row, now + 7d

        // A second, non-canonical cadence row further out — constructed
        // directly, never produced by `SchedulingPass` itself, mirroring
        // `caughtUpSweepsANonCanonicalCadenceRow`'s own setup. Written
        // *after* the canonical (earlier) row, so `fetchPending`'s
        // ascending-`scheduledFor` order places this one last — the
        // opposite of "whichever came first," to keep the assertion honest
        // about which behavior it's actually proving.
        let laterRow = ScheduledReminder(
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: laterDate,
            osNotificationId: "contact-\(contact.id.uuidString)-stray-later-cadence",
            snoozedUntil: laterDate
        )
        try await repositories.reminders.upsert(laterRow)
        #expect(try await repositories.reminders.fetchPending(forContact: contact.id).count == 2)

        let resolved = try await scheduler.pendingSnoozeDate(contactId: contact.id)

        #expect(resolved == laterDate)
    }

    /// A pending cadence row without a floor is the pass's own computed row
    /// for an overdue contact, not a snooze (TF-07c). Reading its
    /// `scheduledFor` as a snooze would hide the contact from Overdue.
    @Test(
        "pendingSnoozeDate ignores a pending cadence row that carries no snooze floor",
        arguments: RepositoryContractBackend.allCases
    )
    func pendingSnoozeDateIgnoresRowWithoutFloor(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let contact = contractContact(id: try contractUUID(523), suffix: "pending-no-floor", tracked: true)
        try await repositories.contacts.upsert(contact)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduler = SchedulingPass(
            reminders: repositories.reminders,
            contacts: repositories.contacts,
            interactions: repositories.interactions,
            window: repositories.window,
            occasions: { _ in [] },
            clock: { now }
        )
        try await repositories.reminders.upsert(ScheduledReminder(
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: now.addingTimeInterval(86_400),
            osNotificationId: "contact-\(contact.id.uuidString)-cadence"
        ))

        let resolved = try await scheduler.pendingSnoozeDate(contactId: contact.id)

        #expect(resolved == nil)
    }

    /// A run after the snoozed slot marks the row fired; it keeps its floor and its slot. The clock is
    /// then set back before the slot with no run, so only the pending filter keeps the fired row out.
    /// `fetchPending` gave that filter for free; the snapshot carries fired rows too.
    @Test(
        "pendingSnoozeDate ignores a spent snooze's fired row",
        arguments: RepositoryContractBackend.allCases
    )
    func pendingSnoozeDateIgnoresAFiredSnoozedRow(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let contact = try await fixture.addContact(1)
        #expect(try await fixture.pass.snooze(contactId: contact.id))
        fixture.setNow("2026-06-17 18:30")

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(row.state == .fired)
        #expect(row.snoozedUntil != nil)
        fixture.setNow("2026-06-17 12:00")
        #expect(try await fixture.pass.pendingSnoozeDate(contactId: contact.id) == nil)
    }

    // MARK: - nextReminderDate (TF-07g)

    /// A contact caught up 1 day ago on a 14-day cadence: the run writes the canonical pending row at the
    /// first 18:00 slot on or after the overdue time, and the read returns that row's time.
    @Test("nextReminderDate is the pending cadence row's slot", arguments: RepositoryContractBackend.allCases)
    func nextReminderDateIsThePendingCadenceSlot(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let contact = try await fixture.addContact(1, cadenceDays: 14, lastInteracted: "2026-06-09 10:00")

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(row.state == .pending)
        #expect(row.scheduledFor == PassFixture.at("2026-06-23 18:00"))
        #expect(try await fixture.pass.nextReminderDate(contactId: contact.id) == row.scheduledFor)
    }

    /// Snooze floors the row at now + 7 days (10:00) and the row lands on that day's 18:00 slot. The read
    /// returns the slot, not the raw floor.
    @Test("nextReminderDate is a snoozed row's slot, not its floor", arguments: RepositoryContractBackend.allCases)
    func nextReminderDateIsTheSnoozedSlot(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let contact = try await fixture.addContact(1)

        #expect(try await fixture.pass.snooze(contactId: contact.id))

        let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(row.snoozedUntil == PassFixture.at("2026-06-17 10:00"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        #expect(try await fixture.pass.nextReminderDate(contactId: contact.id) == row.scheduledFor)
    }

    /// A run after the snoozed slot marks the row fired; the row keeps its floor and its slot. The clock
    /// is then set back before the slot with no run, so only the pending filter keeps the fired row out.
    @Test("nextReminderDate ignores a spent snooze's fired row", arguments: RepositoryContractBackend.allCases)
    func nextReminderDateIgnoresASpentSnooze(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let contact = try await fixture.addContact(1)
        #expect(try await fixture.pass.snooze(contactId: contact.id))
        fixture.setNow("2026-06-17 18:30")

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(row.state == .fired)
        #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        #expect(try await fixture.pass.nextReminderDate(contactId: contact.id) == nil)
        fixture.setNow("2026-06-17 12:00")
        #expect(try await fixture.pass.nextReminderDate(contactId: contact.id) == nil)
    }

    /// At the slot's instant the row is due but still pending, because no run has marked it. The read
    /// treats it as spent.
    @Test(
        "nextReminderDate ignores a due row the run has not marked yet",
        arguments: RepositoryContractBackend.allCases
    )
    func nextReminderDateIgnoresADueRowBeforeTheRunMarksIt(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let contact = try await fixture.addContact(1)
        #expect(try await fixture.pass.snooze(contactId: contact.id))
        fixture.setNow("2026-06-17 18:00")

        #expect(try await fixture.row(fixture.cadenceID(contact))?.state == .pending)
        #expect(try await fixture.pass.nextReminderDate(contactId: contact.id) == nil)
    }
}
