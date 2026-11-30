import Foundation
import Testing
@testable import Fondest

/// Virtual merges in the pass (TF-10, §7 "Scheduling under virtual merges", §9a): one target per
/// group, the member-max anchor, a member's actions acting on the group row, and the run scope.
/// The merge and unmerge cycle carry is in `SchedulingPassGroupTests+Regroup.swift`. Dates are New
/// York local times (`PassFixture`), window every day 18:00-19:00. Mock-backend checks look rows and
/// requests up by the test's own contacts, because the seed cast is scheduled too.
struct SchedulingPassGroupTests {

    // MARK: - One target per group

    /// MUST 1, PR28 exit evidence. Before TF-10 the pass gave each card its own row and request.
    @Test(
        "Two overdue Mom cards merged get one row and one notification",
        arguments: RepositoryContractBackend.allCases
    )
    func twoMomCardsGetOneReminder(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        var cards: [Contact] = []
        for number in [1, 2] {
            let card = Contact(
                id: try contractUUID(7_000 + number), systemContactRef: "mom-\(number)", displayName: "Mom",
                tracked: true, cadenceDays: 7, phoneNumbers: ["+1 555 0100"],
                lastInteractedAt: PassFixture.at("2026-05-0\(number) 10:00"),
                createdAt: PassFixture.at("2026-01-01 10:00"))
            try await fixture.repositories.contacts.upsert(card)
            cards.append(card)
        }
        let (primary, other) = (cards[0], cards[1])

        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await fixture.cadenceRow(other) == nil)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(primary)) != nil)
        #expect(try await fixture.scheduleCalls(PassFixture.requestId(other)).isEmpty)
        #expect(try await fixture.pass.currentGrouping().faceId(of: other.id) == primary.id)

        fixture.setNow("2026-06-10 18:30")
        try await fixture.pass.runFull()
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(primary)])
    }

    /// Before TF-10 the row counted from the primary's own 05-21, so it was overdue on 06-04.
    @Test(
        "The group row counts from the latest interaction of any card",
        arguments: RepositoryContractBackend.allCases
    )
    func groupRowUsesTheMemberMaxAnchor(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1, cadenceDays: 14, lastInteracted: "2026-05-21 10:00")
        let other = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: "2026-06-07 10:00", tracked: false)

        _ = try await fixture.mergeGroup(primary, with: [other])

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.firedCycle == PassFixture.at("2026-06-21 10:00"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-21 18:00"))
        #expect(row.state == .pending)
    }

    @Test("An absorbed card's pending row is cancelled by the merge", arguments: RepositoryContractBackend.allCases)
    func absorbedCardsPendingRowIsCancelledOnMerge(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        #expect(try await fixture.cadenceRow(other) != nil)

        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(try await fixture.cadenceRow(other) == nil)
        let cancel = TransitionCall(id: fixture.cadenceID(other), from: .pending, to: .cancelled, applied: true)
        #expect(await fixture.reminders.transitionLog.contains(cancel))
        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
    }

    @Test("An absorbed card's fired row stays as history", arguments: RepositoryContractBackend.allCases)
    func absorbedCardsFiredRowStaysAsHistory(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30")
        let other = try await fixture.addContact(2)
        try await fixture.pass.runFull()
        let fired = try #require(try await fixture.row(fixture.cadenceID(other)))
        #expect(fired.state == .fired)
        let primary = try await fixture.addContact(1, lastInteracted: "2026-06-05 10:00")

        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(try await fixture.row(fixture.cadenceID(other)) == fired)
        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-12 18:00"))
    }

    // MARK: - A member's actions act on the group row

    enum MemberInteraction: String, CaseIterable, Sendable {
        case caughtUp, caughtUpFromNotification, other, opened

        var value: SchedulingPass.Interaction {
            switch self {
            case .caughtUp: .caughtUp
            case .caughtUpFromNotification: .caughtUpFromNotification
            case .other: .other(.sms)
            case .opened: .opened(.sms)
            }
        }
    }

    /// A merge at 10:00, the group row fired at 18:00. MUST 2: before TF-10, the member's action
    /// cleared and rescheduled only the member, so the group row stayed fired and held.
    private static func firedGroup(_ fixture: PassFixture) async throws -> (primary: Contact, other: Contact) {
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        fixture.setNow("2026-06-10 18:30")
        try await fixture.pass.runFull()
        #expect(try await fixture.row(fixture.cadenceID(primary))?.state == .fired)
        return (primary, other)
    }

    @Test(
        "A member's Caught up, Log other or opened channel clears the group row",
        arguments: RepositoryContractBackend.allCases, MemberInteraction.allCases
    )
    func memberInteractionClearsTheGroupRow(
        backend: RepositoryContractBackend, interaction: MemberInteraction
    ) async throws {
        let fixture = try await PassFixture(backend: backend)
        let (primary, other) = try await Self.firedGroup(fixture)

        #expect(try await fixture.pass.recordInteraction(contactId: other.id, interaction.value))

        let next = try #require(try await fixture.cadenceRow(primary))
        #expect(next.firedCycle == PassFixture.at("2026-06-17 18:30"))
        #expect(try await fixture.cadenceRow(other) == nil)
        let interactions = fixture.repositories.interactions
        #expect(try await interactions.fetchRecent(forContact: other.id, limit: 10).count == 1)
        #expect(try await interactions.fetchRecent(forContact: primary.id, limit: 10).isEmpty)
    }

    @Test("A member's failed log puts the group row back to fired", arguments: RepositoryContractBackend.allCases)
    func failedMemberLogRestoresTheGroupRow(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, interactions: StubInteractionRepository.failing())
        let (primary, other) = try await Self.firedGroup(fixture)
        let fired = try await fixture.row(fixture.cadenceID(primary))

        await #expect(throws: RepositoryFakeFailure.self) {
            try await fixture.pass.recordInteraction(contactId: other.id, .caughtUp)
        }

        #expect(try await fixture.row(fixture.cadenceID(primary)) == fired)
        let id = fixture.cadenceID(primary)
        let log = await fixture.reminders.transitionLog.filter { $0.id == id && $0.applied }
        #expect(log.map(\.to) == [.fired, .userCaughtUp, .fired])
    }

    @Test(
        "Snooze on a member snoozes the group row, and the next run rewrites nothing",
        arguments: RepositoryContractBackend.allCases
    )
    func snoozeOnAMemberSnoozesTheGroupAndTheNextRunRewritesNothing(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(try await fixture.pass.snooze(contactId: other.id))

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.snoozedUntil == PassFixture.at("2026-06-17 10:00"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        #expect(row.firedCycle == PassFixture.at("2026-05-09 10:00"))
        #expect(try await fixture.cadenceRow(other) == nil)
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes)
    }

    // MARK: - Interaction dates and failed writes

    /// MUST 3: merges, runs, Snooze and unmerge never move an interaction date; only the interaction span does.
    @Test("Only the interaction span moves lastInteractedAt", arguments: RepositoryContractBackend.allCases)
    func onlyTheInteractionSpanMovesLastInteractedAt(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        func dates() async throws -> [Date?] {
            var values: [Date?] = []
            for id in [primary.id, other.id] {
                values.append(try await fixture.repositories.contacts.fetch(id: id)?.lastInteractedAt)
            }
            return values
        }
        let before = try await dates()

        let group = try await fixture.mergeGroup(primary, with: [other])
        try await fixture.pass.runFull()
        #expect(try await fixture.pass.snooze(contactId: other.id))
        try await fixture.unmergeGroup(group)
        try await fixture.pass.runFull()
        await #expect(throws: RepositoryFakeFailure.self) {
            try await fixture.pass.regroup { throw RepositoryFakeFailure() }
        }

        #expect(await fixture.contactWrites.lastInteractedAtUpdates == 0)
        #expect(try await dates() == before)
        #expect(try await fixture.pass.recordInteraction(contactId: primary.id, .caughtUp))
        #expect(await fixture.contactWrites.lastInteractedAtUpdates == 1)
    }

    @Test("A group write that throws is rethrown and changes no row", arguments: RepositoryContractBackend.allCases)
    func failedGroupWriteChangesNothing(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let primary = try await fixture.addContact(1)
        _ = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        let fake = try fixture.scheduler()
        let (writes, schedules) = (await fixture.reminders.writeCount, await fake.scheduleCalls.count)

        await #expect(throws: RepositoryFakeFailure.self) {
            try await fixture.pass.regroup { throw RepositoryFakeFailure() }
        }

        #expect(await fixture.reminders.writeCount == writes)
        #expect(await fake.scheduleCalls.count == schedules)
        #expect(try await fixture.pass.currentGrouping().faceId(of: primary.id) == primary.id)
    }

    // MARK: - Scope

    /// A member's own edit runs `run(for:)` for that member, which must reschedule the group row.
    @Test("run(for:) on a member covers its group's row", arguments: RepositoryContractBackend.allCases)
    func runForAMemberCoversItsGroup(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(primary, with: [other])
        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        let later = PassFixture.at("2026-06-09 10:00")
        try await fixture.repositories.contacts.updateLastInteractedAt(id: other.id, at: later)

        try await fixture.pass.run(for: other.id)

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.firedCycle == PassFixture.at("2026-06-16 10:00"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-16 18:00"))
    }

    @Test("A group whose primary isn't tracked has no cadence row", arguments: RepositoryContractBackend.allCases)
    func untrackedPrimaryGroupHasNoCadenceRow(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1, cadenceDays: nil, tracked: false)
        let other = try await fixture.addContact(2)
        try await fixture.pass.runFull()
        #expect(try await fixture.cadenceRow(other) != nil)

        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(try await fixture.cadenceRow(other) == nil)
        #expect(try await fixture.cadenceRow(primary) == nil)
    }

    @Test("An archived primary lets each card schedule alone", arguments: RepositoryContractBackend.allCases)
    func archivedPrimaryLetsCardsScheduleAlone(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        #expect(try await fixture.cadenceRow(other) == nil)

        try await fixture.repositories.contacts.archive(id: primary.id, at: PassFixture.at("2026-06-10 09:00"))
        try await fixture.pass.runFull()

        #expect(try await fixture.cadenceRow(other)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await fixture.cadenceRow(primary) == nil)
    }

    @Test("Zero capacity records only the group's face", arguments: RepositoryContractBackend.allCases)
    func zeroCapacityGroupRecordsOnlyTheFace(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let zero = PassFixture.eveningWindow(quiet: TimeRange(start: TimeOfDay(hour: 17), end: TimeOfDay(hour: 20)))
        let primary = try await fixture.addContact(1, override: zero)
        let other = try await fixture.addContact(2, override: zero)
        let ours: Set<UUID> = [primary.id, other.id]
        try await fixture.pass.runFull()
        #expect(await fixture.pass.zeroCapacityContactIds.intersection(ours) == ours)

        _ = try await fixture.mergeGroup(primary, with: [other])
        #expect(await fixture.pass.zeroCapacityContactIds.intersection(ours) == [primary.id])

        try await fixture.pass.run(for: other.id)
        #expect(await fixture.pass.zeroCapacityContactIds.intersection(ours) == [primary.id])
    }

    // MARK: - Idempotence

    @Test("A second runFull with a group makes no writes or OS calls", arguments: RepositoryContractBackend.allCases)
    func runFullTwiceIsNoOpWithGroups(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, scheduling: true)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        let untracked = try await fixture.addContact(
            3, cadenceDays: nil, lastInteracted: "2026-05-03 10:00", tracked: false)
        _ = try await fixture.mergeGroup(primary, with: [other, untracked])
        try await fixture.pass.runFull()
        let fake = try fixture.scheduler()
        let counts = (await fixture.reminders.writeCount, await fake.scheduleCalls.count, await fake.cancelCalls.count)

        try await fixture.pass.runFull()

        #expect(await fixture.reminders.writeCount == counts.0)
        #expect(await fake.scheduleCalls.count == counts.1)
        #expect(await fake.cancelCalls.count == counts.2)
    }

    @Test("The same merge a second time makes no reminder writes", arguments: RepositoryContractBackend.allCases)
    func regroupTwiceIsNoOp(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        let writes = await fixture.reminders.writeCount

        _ = try await fixture.mergeGroup(primary, with: [other])

        #expect(await fixture.reminders.writeCount == writes)
    }
}

// MARK: - Group helpers

extension PassFixture {
    /// Merges `others` into a group whose primary is `primary`, through `SchedulingPass.regroup`.
    func mergeGroup(_ primary: Contact, with others: [Contact]) async throws -> ContactGroup {
        let group = ContactGroup(
            id: try contractUUID(7_900), displayName: primary.displayName, primaryContactId: primary.id,
            createdAt: Self.at("2026-01-01 10:00"), createdBy: .suggestionAccepted
        )
        let (groups, memberIds) = (repositories.groups, [primary.id] + others.map(\.id))
        try await pass.regroup { try await groups.merge(group, memberIds: memberIds) }
        return group
    }

    /// Unmerges `group` through `SchedulingPass.regroup`.
    func unmergeGroup(_ group: ContactGroup) async throws {
        let (groups, id) = (repositories.groups, group.id)
        try await pass.regroup { try await groups.delete(id: id) }
    }

    /// Delivered requests that name `contacts`, in order, plus any digest.
    func groupDeliveries(_ contacts: Contact...) async throws -> [String] {
        let ids = Set(contacts.map { Self.requestId($0) })
        let fake = try scheduler()
        return await fake.delivered.map(\.identifier).filter { ids.contains($0) || $0.hasPrefix("digest-") }
    }
}
