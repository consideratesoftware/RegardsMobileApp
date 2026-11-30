import Foundation
import Testing
@testable import Fondest

/// The pass's OS calls (TF-07e slice 4, §9a, R57): delivery once per cycle, rows that must never be
/// scheduled, failures that never fail a run, and the permission ruling. Dates are New York local
/// times (`PassFixture`), window every day 18:00-19:00. Mock-backend tests filter calls by the test's
/// own contacts, because the seed cast is scheduled too.
struct SchedulingPassNotificationTests {

    // MARK: - Delivery once

    /// R57 item 6: an overdue contact joins the 18:00 slot in progress at 18:30, so the run writes the
    /// row fired and delivers now. A second run adds nothing, so the user hears it once.
    @Test(
        "An overdue contact joining the slot in progress is delivered now, once",
        arguments: RepositoryContractBackend.allCases
    )
    func overdueContactJoiningTheSlotInProgressDeliversNow(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30", scheduling: true)
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(row.state == .fired)
        #expect(row.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(await fake.delivered.map(\.identifier).filter { $0 == id }.count == 1)
        #expect(try await fixture.pendingRequest(id) == nil)

        let (writes, schedules, cancels) = (
            await fixture.reminders.writeCount, await fake.scheduleCalls.count, await fake.cancelCalls.count)
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes)
        #expect(await fake.scheduleCalls.count == schedules)
        #expect(await fake.cancelCalls.count == cancels)
    }

    /// §9 contract 4 (R5): a birthday today whose 09:00 has passed fires at the next moment. The run at
    /// 12:00 delivers it now; the next run, still on the same day, adds nothing.
    @Test("A late same-day birthday is delivered once", arguments: RepositoryContractBackend.allCases)
    func sameDayLateOccasionIsScheduledOnce(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-10 12:00",
            occasions: try SchedulingPassOccasionTests.birthdays(on: MonthDay(month: 6, day: 10), for: [1]),
            scheduling: true)
        let contact = try await fixture.addContact(1, cadenceDays: nil)
        let id = PassFixture.requestId(contact, .birthday)
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()

        let calls = try await fixture.scheduleCalls(id)
        #expect(calls.map(\.body) == ["🎂 It's Pass 1's birthday today."])
        #expect(calls.first?.kind == .occasion(contactId: contact.id))
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)

        try await fixture.pass.runFull()
        #expect(try await fixture.scheduleCalls(id).count == 1)
    }

    /// The add reaches iOS 1 s after the slot starts, so the fake delivers it at once. The next run marks
    /// the row fired; marking is never a new delivery, so nothing is added again.
    /// Mutation: append marked rows to `delivering` → a second call.
    @Test(
        "A future request whose add lands after its slot start is not added again",
        arguments: RepositoryContractBackend.allCases
    )
    func futureRequestWhoseAddLandsAfterItsSlotIsNotReAdded(backend: RepositoryContractBackend) async throws {
        let slot = PassFixture.at("2026-06-10 18:00")
        let osClock = MutableClock(slot.addingTimeInterval(1))
        let fixture = try await PassFixture(
            backend: backend, scheduling: true, notificationClock: { osClock.now() })
        fixture.setNow(slot.addingTimeInterval(-1))
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)

        fixture.setNow(slot.addingTimeInterval(5))
        osClock.advance(by: 4)
        try await fixture.pass.runFull()

        #expect(try await fixture.row(fixture.cadenceID(contact))?.state == .fired)
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)
    }

    /// Run 1 adds the 18:00 request at 17:59:59. Run 2 starts at 17:59:59.6, so the row is still future,
    /// and iOS delivers the request before the sync reads the pending list at 18:00:01. The sync must
    /// not add it again: the add would deliver at once, a second notification for the same cycle.
    @Test(
        "A pending request that fires during a run is not added again",
        arguments: RepositoryContractBackend.allCases
    )
    func pendingRequestFiringMidRunIsNotReAdded(backend: RepositoryContractBackend) async throws {
        let slot = PassFixture.at("2026-06-10 18:00")
        let osClock = MutableClock(slot.addingTimeInterval(-1))
        let fixture = try await PassFixture(
            backend: backend, scheduling: true, notificationClock: { osClock.now() })
        fixture.setNow(slot.addingTimeInterval(-1))
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(try await fixture.pendingRequest(id)?.fireDate == slot)

        fixture.setNow(slot.addingTimeInterval(-0.4))
        let passClock = fixture.clock
        await fake.setBeforePendingRead {
            let later = slot.addingTimeInterval(1)
            osClock.advance(by: later.timeIntervalSince(osClock.now()))
            passClock.advance(by: later.timeIntervalSince(passClock.now()))
        }
        try await fixture.pass.runFull()

        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)
    }

    /// 8 late same-day birthdays are delivered now and 60 later birthdays are future. The adds go out
    /// back to back, so all of them together must stay under iOS's 64 pending requests.
    @Test("Immediate and future adds together stay under 64", arguments: RepositoryContractBackend.allCases)
    func immediateAndFutureAddsStayUnderTheLimit(backend: RepositoryContractBackend) async throws {
        let today = MonthDay(month: 6, day: 10)
        let later = (7...12).flatMap { month in (1...10).map { MonthDay(month: month, day: $0) } }
        let days = Array(repeating: today, count: 8) + later
        let ids = try (1...days.count).map { try contractUUID(7_000 + $0) }
        let byId = Dictionary(uniqueKeysWithValues: zip(ids, days))
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-10 12:00",
            occasions: { contacts in
                contacts.compactMap { contact in
                    byId[contact.id].map {
                        ContactOccasion(contactId: contact.id, kind: .birthday, monthDay: $0, label: "Birthday")
                    }
                }
            },
            scheduling: true)
        for number in 1...days.count {
            _ = try await fixture.addContact(number, cadenceDays: nil)
        }
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()

        let ours = Set(ids)
        let delivered = await fake.delivered.filter { $0.contactId.map(ours.contains) ?? false }
        #expect(delivered.count == 8)
        #expect(await fake.scheduleCalls.count <= SchedulingPass.pendingRequestLimit)
    }

    enum DueKind: String, CaseIterable, Sendable {
        case cadence
        case birthday
    }

    /// R57 item 6: `run(for: A)` doesn't cover B, so B's pending row 1 h in the past stays pending. The sync
    /// plans across every contact, and must never add a request whose time has passed: iOS would deliver it
    /// now, outside the slot. Mutation: drop `scheduledFor > now` → B is scheduled.
    @Test(
        "A due row another run left pending is never scheduled",
        arguments: RepositoryContractBackend.allCases, DueKind.allCases
    )
    func dueRowFromAnEarlierRunIsNeverScheduled(backend: RepositoryContractBackend, kind: DueKind) async throws {
        let fixture = try await PassFixture(
            backend: backend,
            occasions: try SchedulingPassOccasionTests.birthdays(on: MonthDay(month: 6, day: 10), for: [2]),
            scheduling: true)
        let first = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, cadenceDays: kind == .cadence ? 7 : nil)
        let reminderKind: ReminderKind = kind == .cadence ? .cadence : .birthday
        try await fixture.repositories.reminders.upsert(ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: other.id, kind: reminderKind),
            contactId: other.id,
            kind: reminderKind,
            occasionDate: kind == .birthday ? "06-10" : nil,
            scheduledFor: PassFixture.at("2026-06-10 09:00"),
            osNotificationId: PassFixture.requestId(other, reminderKind),
            firedCycle: kind == .cadence ? PassFixture.at("2026-05-08 10:00") : nil))

        try await fixture.pass.run(for: first.id)

        #expect(try await fixture.scheduleCalls(PassFixture.requestId(first)).count == 1)
        let otherCalls = try await fixture.scheduler().scheduleCalls.filter { $0.contactId == other.id }
        #expect(otherCalls.isEmpty)
    }

    /// A due pending row whose contact was untracked is retired fired by the orphan sweep. It gets no request.
    @Test("An orphaned due row gets no request", arguments: RepositoryContractBackend.allCases)
    func orphanedDueRowGetsNoRequest(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let orphan = try await fixture.addContact(1, tracked: false)
        let rowId = fixture.cadenceID(orphan)
        try await fixture.repositories.reminders.upsert(ScheduledReminder(
            id: rowId, contactId: orphan.id, kind: .cadence,
            scheduledFor: PassFixture.at("2026-06-10 09:00"), osNotificationId: PassFixture.requestId(orphan)))

        try await fixture.pass.runFull()

        #expect(await fixture.reminders.transitionLog.contains(
            TransitionCall(id: rowId, from: .pending, to: .fired, applied: true)))
        #expect(try await fixture.repositories.reminders.fetchPending(forContact: orphan.id).isEmpty)
        #expect(try await fixture.scheduler().scheduleCalls.allSatisfy { $0.contactId != orphan.id })
    }

    enum FiredRewrite: String, CaseIterable, Sendable {
        /// A lengthened cadence that is still overdue stamps its new cycle on the fired row.
        case stamp
        /// A fired row with no cycle, slotted before the anchor on a 25-hour day, is derived again at the
        /// same slot and rewritten with its cycle.
        case nullCycle
    }

    /// A rewrite of a fired row at its own `scheduledFor` is the same cycle's notification, which already
    /// went out. Mutation: drop the exclusion in `isNewDelivery` → the null-cycle rewrite is delivered.
    @Test(
        "A fired row rewritten at its own slot gets no request",
        arguments: RepositoryContractBackend.allCases, FiredRewrite.allCases
    )
    func stampedFiredRowGetsNoRequest(backend: RepositoryContractBackend, rewrite: FiredRewrite) async throws {
        switch rewrite {
        case .stamp:
            let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30", scheduling: true)
            var contact = try await fixture.addContact(1)
            try await fixture.pass.runFull()
            #expect(try await fixture.scheduleCalls(PassFixture.requestId(contact)).count == 1)
            contact.cadenceDays = 8
            try await fixture.repositories.contacts.upsert(contact)

            try await fixture.pass.runFull()

            let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
            #expect(row.firedCycle == PassFixture.at("2026-05-09 10:00"))
            #expect(try await fixture.scheduleCalls(PassFixture.requestId(contact)).count == 1)
        case .nullCycle:
            let fixture = try await PassFixture(
                backend: backend,
                window: ReminderWindow(
                    allowedDays: .allDays,
                    allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 0), end: TimeOfDay(hour: 23, minute: 59))],
                    quietHours: nil, timezoneIdentifier: "America/Los_Angeles"),
                scheduling: true)
            let contact = Contact(
                id: try contractUUID(7_001), systemContactRef: "pass-1", displayName: "Pass 1", tracked: true,
                cadenceDays: 1, lastInteractedAt: EngineFixtures.date("2026-11-01T00:30:00-07:00"),
                createdAt: EngineFixtures.date("2026-01-01T10:00:00-08:00"))
            try await fixture.repositories.contacts.upsert(contact)
            let slot = EngineFixtures.date("2026-11-01T00:00:00-07:00")
            try await fixture.repositories.reminders.upsert(ScheduledReminder(
                id: fixture.cadenceID(contact), contactId: contact.id, kind: .cadence, scheduledFor: slot,
                osNotificationId: PassFixture.requestId(contact), state: .fired))
            fixture.setNow(EngineFixtures.date("2026-11-01T23:45:00-08:00"))

            try await fixture.pass.runFull()

            let row = try #require(try await fixture.row(fixture.cadenceID(contact)))
            #expect(row.state == .fired)
            #expect(row.scheduledFor == slot)
            #expect(row.firedCycle == EngineFixtures.date("2026-11-01T23:30:00-08:00"))
            #expect(try await fixture.scheduleCalls(PassFixture.requestId(contact)).isEmpty)
        }
    }

    /// The device clock jumps past the birthday's 09:00 before iOS fires it (the OS clock lags). The run
    /// marks the row fired, and the diff leaves the request alone because its fire date has passed, so iOS
    /// still delivers it once. Mutation: cancel undesired requests whatever their fire date → cancelled.
    @Test(
        "A forward clock jump leaves the occasion request to fire",
        arguments: RepositoryContractBackend.allCases
    )
    func forwardClockJumpLeavesTheOccasionRequestToFire(backend: RepositoryContractBackend) async throws {
        let osClock = MutableClock(PassFixture.at("2026-06-11 20:00"))
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-11 20:00",
            occasions: try SchedulingPassOccasionTests.birthdays(for: [1]),
            scheduling: true, notificationClock: { osClock.now() })
        let contact = try await fixture.addContact(1, cadenceDays: nil)
        let id = PassFixture.requestId(contact, .birthday)
        let fake = try fixture.scheduler()
        try await fixture.pass.runFull()
        #expect(try await fixture.pendingRequest(id)?.fireDate == PassFixture.at("2026-06-12 09:00"))

        fixture.setNow("2026-06-12 10:00")
        osClock.advance(by: PassFixture.at("2026-06-12 08:59").timeIntervalSince(osClock.now()))
        try await fixture.pass.runFull()

        #expect(try await fixture.row(SchedulingPass.reminderID(contactId: contact.id, kind: .birthday))?.state
                == .fired)
        #expect(await fake.cancelCalls.allSatisfy { !$0.contains(id) })
        #expect(try await fixture.pendingRequest(id) != nil)

        osClock.advance(by: 60)
        #expect(try await fixture.pendingRequest(id) == nil)
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)
    }

    // MARK: - Failures

    /// iOS refuses adds while notifications are off. The run still writes its rows and returns, and the
    /// next run adds what was refused, because the diff keeps no state.
    @Test("A failed add never fails the run", arguments: RepositoryContractBackend.allCases)
    func failedScheduleDoesNotFailTheRun(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let fake = try fixture.scheduler()
        await fake.setScheduleFails(true)
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)

        try await fixture.pass.runFull()

        #expect(try await fixture.cadenceRow(contact)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(try await fixture.pendingRequest(id) == nil)

        await fake.setScheduleFails(false)
        try await fixture.pass.runFull()
        #expect(try await fixture.pendingRequest(id)?.fireDate == PassFixture.at("2026-06-10 18:00"))
    }

    /// Retry ruling (§9a): an immediate delivery is tried only by the run that wrote its row fired. A later
    /// run may be after the slot ends, so it would land outside the window.
    @Test("A refused immediate delivery is not retried", arguments: RepositoryContractBackend.allCases)
    func failedImmediateRequestIsNotRetriedOnTheNextRun(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30", scheduling: true)
        let fake = try fixture.scheduler()
        await fake.setScheduleFails(true)
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)

        try await fixture.pass.runFull()
        #expect(try await fixture.row(fixture.cadenceID(contact))?.state == .fired)
        #expect(try await fixture.scheduleCalls(id).count == 1)

        await fake.setScheduleFails(false)
        try await fixture.pass.runFull()
        #expect(try await fixture.scheduleCalls(id).count == 1)
        #expect(await fake.delivered.allSatisfy { $0.identifier != id })
    }

    /// A joins the slot in progress, then B's write throws and the run throws. The sync still runs, so A
    /// is delivered; the next run delivers nothing more for A. Old code skipped the sync on a throw.
    @Test("A later step throwing still delivers the row the run wrote fired")
    func laterStepThrowingStillDeliversTheJoinedRow() async throws {
        let failing = try contractUUID(7_002)
        let fixture = try await PassFixture(
            backend: .grdb, now: "2026-06-10 18:30", scheduling: true, failUpsertsForContact: failing)
        let first = try await fixture.addContact(1)
        _ = try await fixture.addContact(2)
        let id = PassFixture.requestId(first)
        let fake = try fixture.scheduler()

        await #expect(throws: RepositoryFakeFailure.self) { try await fixture.pass.runFull() }
        #expect(await fake.delivered.map(\.identifier) == [id])

        await #expect(throws: RepositoryFakeFailure.self) { try await fixture.pass.runFull() }
        #expect(try await fixture.scheduleCalls(id).count == 1)
    }

    // MARK: - Permission

    /// The permission ruling (§9 triggers): the pass never reads the authorization status. It plans the same
    /// way undecided or denied, and iOS keeps or refuses each add.
    @Test(
        "Scheduling does not wait for permission",
        arguments: [NotificationAuthorizationStatus.notDetermined, .denied]
    )
    func schedulingDoesNotWaitForPermission(status: NotificationAuthorizationStatus) async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let clock = fixture.clock
        let fake = ScriptedNotifications(status: status, clock: { clock.now() })
        let pass = SchedulingPass(
            reminders: fixture.reminders, contacts: fixture.repositories.contacts,
            interactions: fixture.repositories.interactions, window: fixture.repositories.window,
            occasions: { _ in [] }, notifications: fake, clock: { clock.now() })
        let contact = try await fixture.addContact(1)

        try await pass.runFull()

        #expect(await fake.pendingRequests().map(\.identifier) == [PassFixture.requestId(contact)])
        #expect(await fake.statusReads == 0)
    }
}

// MARK: - Plan change while a request fires

extension SchedulingPassNotificationTests {
    /// Run 1 adds contact 1's 18:00 request. Contact 2 joins the same slot, so run 2 plans 1 digest in
    /// place of the single request. The pass clock passes 18:00 during the run while iOS still lists the
    /// single request. The digest is past the cutoff, so the sync must leave the single request to fire:
    /// cancelling it would lose the cycle. Mutation: cancel after `now` → cancelled, never delivered.
    @Test(
        "A firing request whose slot becomes a digest still fires once",
        arguments: RepositoryContractBackend.allCases
    )
    func firingRequestWhosePlanChangesIsNotLost(backend: RepositoryContractBackend) async throws {
        let slot = PassFixture.at("2026-06-10 18:00")
        let osClock = MutableClock(slot.addingTimeInterval(-1))
        let fixture = try await PassFixture(
            backend: backend, scheduling: true, notificationClock: { osClock.now() })
        fixture.setNow(slot.addingTimeInterval(-1))
        let first = try await fixture.addContact(1)
        let id = PassFixture.requestId(first)
        let fake = try fixture.scheduler()

        try await fixture.pass.runFull()
        #expect(try await fixture.pendingRequest(id)?.fireDate == slot)

        let second = try await fixture.addContact(2)
        fixture.setNow(slot.addingTimeInterval(-0.4))
        let passClock = fixture.clock
        await fake.setBeforePendingRead {
            osClock.advance(by: slot.addingTimeInterval(-0.2).timeIntervalSince(osClock.now()))
            passClock.advance(by: slot.addingTimeInterval(1).timeIntervalSince(passClock.now()))
        }
        try await fixture.pass.runFull()
        await fake.setBeforePendingRead {}

        #expect(try await fixture.cadenceRow(second)?.scheduledFor == slot)
        #expect(await fake.cancelCalls.allSatisfy { !$0.contains(id) })
        let digestId = "digest-\(Int(slot.timeIntervalSince1970))"
        #expect(await fake.scheduleCalls.allSatisfy { $0.identifier != digestId })

        osClock.advance(by: 2)
        #expect(try await fixture.pendingRequest(id) == nil)
        #expect(await fake.delivered.filter { $0.identifier == id }.count == 1)
    }

    // MARK: - First names

    /// §9 contract 5 and §11 item 7 (TF-12): notification copy names people by first name. Leia's
    /// cadence request and her late same-day birthday, then Leia and Luke sharing a slot. GRDB only:
    /// the mock's seed cast shares the 18:00 slot, so its digest holds other names.
    @Test("Notification copy uses first names")
    func notificationCopyUsesFirstNames() async throws {
        let birthday = try await PassFixture(
            backend: .grdb, now: "2026-06-10 12:00",
            occasions: try SchedulingPassOccasionTests.birthdays(on: MonthDay(month: 6, day: 10), for: [1]),
            scheduling: true)
        let leia = try await Self.named(birthday, 1, given: "Leia", family: "Organa")

        try await birthday.pass.runFull()

        #expect(try await birthday.scheduleCalls(PassFixture.requestId(leia)).map(\.body)
            == ["Time to catch up with Leia."])
        #expect(try await birthday.scheduleCalls(PassFixture.requestId(leia, .birthday)).map(\.body)
            == ["🎂 It's Leia's birthday today."])

        let digest = try await PassFixture(backend: .grdb, scheduling: true)
        _ = try await Self.named(digest, 1, given: "Leia", family: "Organa")
        _ = try await Self.named(digest, 2, given: "Luke", family: "Skywalker")

        try await digest.pass.runFull()

        let digests = try await digest.scheduler().scheduleCalls.filter { $0.kind == .digest }
        #expect(digests.map(\.body) == ["Leia and Luke are overdue."])
    }

    /// A fixture contact with the name the import would store.
    private static func named(_ fixture: PassFixture, _ number: Int, given: String, family: String)
        async throws -> Contact {
        var contact = try await fixture.addContact(number)
        contact.displayName = "\(given) \(family)"
        contact.givenName = given
        try await fixture.repositories.contacts.upsert(contact)
        return contact
    }
}
