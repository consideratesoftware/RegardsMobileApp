import Foundation
import Testing
@testable import Regards

/// Delete everything's erase under the pass lock (TF-15, §9a Lock).
struct SchedulingPassEraseTests {
    private actor BodyRecord {
        private(set) var sawTheRunsRow: Bool?
        func record(_ seen: Bool) { sawTheRunsRow = seen }
    }

    @Test(
        "Erase waits for a run in flight, and a run after it writes nothing",
        arguments: RepositoryContractBackend.allCases
    )
    func eraseWaitsForARunInFlight(backend: RepositoryContractBackend) async throws {
        let gate = AsyncGate()
        let fixture = try await PassFixture(backend: backend, upsertGate: gate)
        let contact = try await fixture.addContact(1)
        let record = BodyRecord()

        let run = Task { try await fixture.pass.runFull() }
        await gate.waitUntilArrived()
        let erase = Task {
            try await fixture.pass.erase {
                let seen = try await fixture.cadenceRow(contact) != nil
                await record.record(seen)
                try await fixture.repositories.data.eraseAll()
            }
        }
        // The run holds the lock while it is parked before its write.
        for _ in 0..<20 { await Task.yield() }
        #expect(await record.sawTheRunsRow == nil)

        await gate.open()
        try await run.value
        try await erase.value

        #expect(await record.sawTheRunsRow == true)
        #expect(try await fixture.repositories.reminders.fetchSchedule().reminders.isEmpty)
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes)
        #expect(try await fixture.cadenceRow(contact) == nil)
    }

    // MARK: - Every other lock holder

    /// The other entries that take the pass lock (§9a Lock).
    enum Holder: String, CaseIterable, Sendable {
        case snooze, caughtUp, logOther, merge, unmerge, runForOneContact
    }

    /// What the operation reported, so one test body checks every holder.
    enum Outcome: Equatable, Sendable {
        case returned(Bool?)
        case notFound
        case memberUnavailable
        case unexpected(String)
    }

    /// Where the operation sits when the erase starts, relative to the lock.
    enum Timing: String, CaseIterable, Sendable {
        /// It queues for the lock while the erase holds it.
        case waitingBehindTheErase
        /// It starts after the erase has finished.
        case afterTheErase
    }

    /// A holder and its timing, as 1 argument: a test takes at most 2 argument lists.
    struct Late: Sendable, CustomTestStringConvertible {
        let holder: Holder
        let timing: Timing
        var testDescription: String { "\(holder.rawValue), \(timing.rawValue)" }
        static let allCases = Holder.allCases.flatMap { holder in
            Timing.allCases.map { Late(holder: holder, timing: $0) }
        }
    }

    private actor Started {
        private(set) var didStart = false
        func start() { didStart = true }
    }

    /// The operation holds the lock, parked before its first row write. The erase
    /// must wait for it, so the write lands before the wipe and is wiped with the rest.
    /// Fails if `erase(_:)` takes no lock: the body runs while the operation is parked,
    /// and the operation's row and request land after the wipe.
    @Test(
        "Erase waits for a lock holder in flight, and nothing survives",
        arguments: RepositoryContractBackend.allCases, Holder.allCases
    )
    func eraseWaitsForALockHolderInFlight(backend: RepositoryContractBackend, holder: Holder) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let (first, second) = try await Self.prepare(holder, fixture)
        let gate = AsyncGate()
        await fixture.reminders.holdNextUpsert(on: gate)
        let started = Started()

        let operation = Task { await Self.perform(holder, fixture, first, second) }
        await gate.waitUntilArrived()
        let erase = Task {
            try await fixture.pass.erase {
                await started.start()
                try await fixture.repositories.data.eraseAll()
                await fixture.notifications?.removeAll()
            }
        }
        // The operation holds the lock while it is parked before its write.
        for _ in 0..<20 { await Task.yield() }
        #expect(await !started.didStart)

        await gate.open()
        let outcome = await operation.value
        try await erase.value

        #expect(outcome == Self.inFlightOutcome(holder))
        #expect(try await fixture.scheduler().removeAllCalls == 1)
        try await Self.expectNothingSurvives(fixture)
    }

    /// The operation runs on the emptied database: it reports failure or finds
    /// nothing, and writes no row and no request. Fails if `erase(_:)` takes no
    /// lock, for the waiting case: the operation runs before the wipe and succeeds.
    @Test(
        "A lock holder after the erase finds nothing and writes nothing",
        arguments: RepositoryContractBackend.allCases, Late.allCases
    )
    func aLockHolderAfterTheEraseWritesNothing(backend: RepositoryContractBackend, late: Late) async throws {
        let (holder, timing) = (late.holder, late.timing)
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let (first, second) = try await Self.prepare(holder, fixture)
        let outcome: Outcome
        switch timing {
        case .waitingBehindTheErase:
            let gate = AsyncGate()
            let erase = Task {
                try await fixture.pass.erase {
                    await gate.wait()
                    try await fixture.repositories.data.eraseAll()
                    await fixture.notifications?.removeAll()
                }
            }
            await gate.waitUntilArrived()
            let writes = await fixture.reminders.writeCount
            let operation = Task { await Self.perform(holder, fixture, first, second) }
            for _ in 0..<20 { await Task.yield() }
            // The erase holds the lock, so the operation has written nothing yet.
            #expect(await fixture.reminders.writeCount == writes)
            await gate.open()
            try await erase.value
            outcome = await operation.value
        case .afterTheErase:
            try await Self.eraseLikeDeleteEverything(fixture)
            outcome = await Self.perform(holder, fixture, first, second)
        }

        #expect(outcome == Self.afterEraseOutcome(holder))
        try await Self.expectNothingSurvives(fixture)
        // A run after both writes nothing either.
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes)
        try await Self.expectNothingSurvives(fixture)
    }

    /// Pin. A Contacts reconcile's cycle carry, with its snapshot taken before the erase and
    /// the family changed through the groups repository, writes nothing: queued behind the
    /// erase it reads the emptied database after taking the lock, and run after it finds the
    /// same.
    @Test(
        "A cycle carry queued behind the erase, or run after it, writes nothing",
        arguments: RepositoryContractBackend.allCases, Timing.allCases
    )
    func aCycleCarryAfterTheEraseWritesNothing(backend: RepositoryContractBackend, timing: Timing) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let first = try await fixture.addContact(1)
        let second = try await fixture.addContact(2, lastInteracted: "2026-06-08 10:00")
        try await fixture.pass.runFull()
        let before = try await fixture.repositories.reminders.fetchSchedule()
        // The family changes with no regroup, so a carry that read this state would write.
        let group = ContactGroup(
            id: try contractUUID(7_900), displayName: first.displayName, primaryContactId: first.id,
            createdAt: PassFixture.at("2026-01-01 10:00"), createdBy: .suggestionAccepted)
        try await fixture.repositories.groups.merge(group, memberIds: [first.id, second.id])

        switch timing {
        case .waitingBehindTheErase:
            let gate = AsyncGate()
            let erase = Task {
                try await fixture.pass.erase {
                    await gate.wait()
                    try await fixture.repositories.data.eraseAll()
                    await fixture.notifications?.removeAll()
                }
            }
            await gate.waitUntilArrived()
            let writes = await fixture.reminders.writeCount
            let carry = Task { try await fixture.pass.carryCycles(since: before) }
            for _ in 0..<20 { await Task.yield() }
            #expect(await fixture.reminders.writeCount == writes)
            await gate.open()
            try await erase.value
            try await carry.value
        case .afterTheErase:
            try await Self.eraseLikeDeleteEverything(fixture)
        }
        let writes = await fixture.reminders.writeCount
        if timing == .afterTheErase {
            try await fixture.pass.carryCycles(since: before)
        }

        #expect(await fixture.reminders.writeCount == writes)
        try await Self.expectNothingSurvives(fixture)
    }

    /// Contact 1 is overdue since 05-08 and contact 2 is due on 06-15, so each
    /// holder writes a row once it runs. `unmerge` starts with them merged, and
    /// `runForOneContact` with a new window override on contact 1 that the run
    /// moves its slot into. A full run first leaves rows and OS requests to erase.
    private static func prepare(_ holder: Holder, _ fixture: PassFixture) async throws -> (Contact, Contact) {
        let first = try await fixture.addContact(1)
        let second = try await fixture.addContact(2, lastInteracted: "2026-06-08 10:00")
        if holder == .unmerge {
            _ = try await fixture.mergeGroup(first, with: [second])
        }
        try await fixture.pass.runFull()
        if holder == .runForOneContact {
            let override = PassFixture.eveningWindow(start: 20, end: 21)
            let contacts = fixture.repositories.contacts
            #expect(try await contacts.updateReminderWindowOverride(id: first.id, window: override))
        }
        #expect(try await !fixture.scheduler().pendingRequests().isEmpty)
        return (first, second)
    }

    private static func perform(
        _ holder: Holder, _ fixture: PassFixture, _ first: Contact, _ second: Contact
    ) async -> Outcome {
        do {
            switch holder {
            case .snooze:
                return .returned(try await fixture.pass.snooze(contactId: first.id))
            case .caughtUp:
                return .returned(try await fixture.pass.recordInteraction(contactId: first.id, .caughtUp))
            case .logOther:
                return .returned(try await fixture.pass.recordInteraction(contactId: first.id, .other(.sms)))
            case .merge:
                _ = try await fixture.mergeGroup(first, with: [second])
            case .unmerge:
                let (groups, id) = (fixture.repositories.groups, try contractUUID(7_900))
                try await fixture.pass.regroup { try await groups.delete(id: id) }
            case .runForOneContact:
                try await fixture.pass.run(for: first.id)
            }
            return .returned(nil)
        } catch DataError.notFound {
            return .notFound
        } catch ContactGroupWriteError.memberUnavailable {
            return .memberUnavailable
        } catch {
            return .unexpected(String(describing: error))
        }
    }

    /// Each holder succeeds: it ran before the wipe.
    private static func inFlightOutcome(_ holder: Holder) -> Outcome {
        switch holder {
        case .snooze, .caughtUp, .logOther: .returned(true)
        case .merge, .unmerge, .runForOneContact: .returned(nil)
        }
    }

    /// On the emptied database: Snooze refuses, Caught up and Log other find no
    /// contact, a merge finds no member, and an unmerge or a run finds nothing to change.
    private static func afterEraseOutcome(_ holder: Holder) -> Outcome {
        switch holder {
        case .snooze: .returned(false)
        case .caughtUp, .logOther: .notFound
        case .merge: .memberUnavailable
        case .unmerge, .runForOneContact: .returned(nil)
        }
    }

    /// `AppLaunchCoordinator.deleteEverything()`'s step: the database, then every OS request.
    private static func eraseLikeDeleteEverything(_ fixture: PassFixture) async throws {
        try await fixture.pass.erase {
            try await fixture.repositories.data.eraseAll()
            await fixture.notifications?.removeAll()
        }
    }

    /// Every user table is empty but the 2 singleton rows, and no OS request is pending.
    private static func expectNothingSurvives(_ fixture: PassFixture) async throws {
        let exportedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try await fixture.repositories.data.exportJSON(exportedAt: exportedAt)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tables = try #require(object["tables"] as? [String: [Any]])
        #expect(Set(tables.keys) == AppDataContractTests.tableNames)
        for (name, rows) in tables {
            let expected = name == "ReminderWindow" || name == "UserProfile" ? 1 : 0
            #expect(rows.count == expected, "\(name) has \(rows.count) rows")
        }
        #expect(try await fixture.scheduler().pendingRequests().isEmpty)
    }
}
