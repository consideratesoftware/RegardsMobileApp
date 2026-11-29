import Foundation
import Testing
@testable import Regards

/// `SchedulingPass.regroup`'s cycle carry (TF-10, §9a, MUST 3 and 4): a merge or unmerge moves a
/// target's anchor with no interaction, and must not notify again for a cycle that already fired
/// after the last interaction, or lose a snooze. Split from `SchedulingPassGroupTests` at SwiftLint's
/// type-length limit. The mutation "drop the carry" (make `carryCycles` return at once) fails each
/// test marked so.
extension SchedulingPassGroupTests {

    // MARK: - Merge

    /// How the member's notification was seen before the merge.
    enum Delivery: String, CaseIterable, Sendable {
        /// A run marked the member's row fired.
        case marked
        /// iOS delivered it while the app was open, so no run has marked the row yet.
        case notYetMarked
    }

    /// The member M (cadence 7) is notified at 06-09 18:00, after its last interaction. The primary P
    /// (cadence 8) has an older interaction, so its own row waits for 06-10 18:00. The merge on 06-10
    /// moves P's anchor to M's 06-02 09:00, so the group is overdue since 06-10 09:00 and that cycle
    /// already fired. Fails under "drop the carry": P is delivered at 06-10 18:00.
    @Test(
        "A merge after a member was notified doesn't notify again",
        arguments: RepositoryContractBackend.allCases, Delivery.allCases
    )
    func mergeAfterAMemberWasNotifiedDoesNotNotifyAgain(
        backend: RepositoryContractBackend, delivery: Delivery
    ) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-09 10:00", scheduling: true)
        let primary = try await fixture.addContact(1, cadenceDays: 8, lastInteracted: "2026-06-02 08:00")
        let other = try await fixture.addContact(2, cadenceDays: 7, lastInteracted: "2026-06-02 09:00")
        try await fixture.pass.runFull()
        fixture.setNow("2026-06-09 18:30")
        switch delivery {
        case .marked:
            try await fixture.pass.runFull()
        case .notYetMarked:
            _ = try await fixture.scheduler().pendingRequests()
            #expect(try await fixture.row(fixture.cadenceID(other))?.state == .pending)
        }
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(other)])
        fixture.setNow("2026-06-10 10:00")

        _ = try await fixture.mergeGroup(primary, with: [other])

        let row = try #require(try await fixture.row(fixture.cadenceID(primary)))
        #expect(row.state == .fired)
        #expect(row.scheduledFor == PassFixture.at("2026-06-09 18:00"))
        #expect(row.firedCycle == PassFixture.at("2026-06-10 09:00"))
        #expect(try await fixture.pendingRequest(PassFixture.requestId(primary)) == nil)
        fixture.setNow("2026-06-10 18:30")
        try await fixture.pass.runFull()
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(other)])
    }

    /// P was notified at 06-10 18:00; M's interaction at 18:20 answers that cycle for the group.
    @Test(
        "A merge with a newer member interaction starts a new group cycle",
        arguments: RepositoryContractBackend.allCases
    )
    func mergeWithANewerMemberInteractionStartsANewGroupCycle(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30", scheduling: true)
        let primary = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        #expect(try await fixture.row(fixture.cadenceID(primary))?.state == .fired)
        let other = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: "2026-06-10 18:20", tracked: false)

        _ = try await fixture.mergeGroup(primary, with: [other])

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.firedCycle == PassFixture.at("2026-06-17 18:20"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-18 18:00"))
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(primary)])
    }

    enum SnoozedCard: String, CaseIterable, Sendable {
        /// P is snoozed and due; M is due.
        case primary
        /// M is snoozed; the group is due on 06-13, before the floor. Fails under "drop the carry".
        case memberWithThePrimaryNotYetDue
    }

    @Test("A merge keeps a snooze still ahead", arguments: RepositoryContractBackend.allCases, SnoozedCard.allCases)
    func mergeKeepsAPendingSnooze(backend: RepositoryContractBackend, snoozed: SnoozedCard) async throws {
        let fixture = try await PassFixture(backend: backend)
        let primary = try await fixture.addContact(
            1, lastInteracted: snoozed == .primary ? "2026-05-01 10:00" : "2026-06-06 10:00")
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        #expect(try await fixture.pass.snooze(contactId: snoozed == .primary ? primary.id : other.id))

        _ = try await fixture.mergeGroup(primary, with: [other])

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.snoozedUntil == PassFixture.at("2026-06-17 10:00"))
        #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        #expect(try await fixture.cadenceRow(other) == nil)
    }

    // MARK: - Unmerge

    /// P (own anchor 06-01, overdue 06-08) and M (own anchor 06-03, overdue 06-10 10:00), merged on
    /// 06-04, so the group row is slotted at 06-10 18:00. At 18:30 the group was notified.
    private static func notifiedGroup(
        _ fixture: PassFixture, delivery: Delivery
    ) async throws -> (group: ContactGroup, primary: Contact, other: Contact) {
        let primary = try await fixture.addContact(1, lastInteracted: "2026-06-01 10:00")
        let other = try await fixture.addContact(2, lastInteracted: "2026-06-03 10:00")
        let group = try await fixture.mergeGroup(primary, with: [other])
        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        fixture.setNow("2026-06-10 18:30")
        switch delivery {
        case .marked: try await fixture.pass.runFull()
        case .notYetMarked: _ = try await fixture.scheduler().pendingRequests()
        }
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(primary)])
        return (group, primary, other)
    }

    /// MUST 4. Fails under "drop the carry": M joins the 18:00 slot in progress and is delivered at once.
    @Test(
        "An unmerge after the group was notified doesn't notify again",
        arguments: RepositoryContractBackend.allCases, Delivery.allCases
    )
    func unmergeAfterTheGroupFiredDoesNotNotifyAgain(
        backend: RepositoryContractBackend, delivery: Delivery
    ) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-04 12:00", scheduling: true)
        let (group, primary, other) = try await Self.notifiedGroup(fixture, delivery: delivery)

        try await fixture.unmergeGroup(group)

        let mine = try #require(try await fixture.row(fixture.cadenceID(other)))
        #expect(mine.state == .fired)
        #expect(mine.firedCycle == PassFixture.at("2026-06-10 10:00"))
        let held = try #require(try await fixture.row(fixture.cadenceID(primary)))
        #expect(held.state == .fired)
        #expect(held.scheduledFor == PassFixture.at("2026-06-10 18:00"))
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(primary)])
        try await fixture.pass.runFull()
        #expect(try await fixture.groupDeliveries(primary, other) == [PassFixture.requestId(primary)])
    }

    enum MemberDue: String, CaseIterable, Sendable {
        /// M's own overdue time, 06-10 10:00, has passed.
        case due
        /// M's own overdue time, 06-13 10:00, is ahead and before the floor. Fails under "drop the carry".
        case notYetDue
    }

    @Test(
        "An unmerge of a snoozed group keeps the snooze on each card",
        arguments: RepositoryContractBackend.allCases, MemberDue.allCases
    )
    func unmergeOfASnoozedGroupKeepsTheSnoozeOnEachCard(
        backend: RepositoryContractBackend, member: MemberDue
    ) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-07 12:00")
        let primary = try await fixture.addContact(1, lastInteracted: "2026-06-01 10:00")
        let other = try await fixture.addContact(
            2, lastInteracted: member == .due ? "2026-06-03 10:00" : "2026-06-06 10:00")
        let group = try await fixture.mergeGroup(primary, with: [other])
        fixture.setNow("2026-06-10 11:00")
        #expect(try await fixture.pass.snooze(contactId: other.id))
        fixture.setNow("2026-06-10 12:00")

        try await fixture.unmergeGroup(group)

        for card in [primary, other] {
            let row = try #require(try await fixture.cadenceRow(card))
            #expect(row.snoozedUntil == PassFixture.at("2026-06-17 11:00"))
            #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        }
    }

    @Test(
        "An unmerge before the group was notified schedules each card on its own",
        arguments: RepositoryContractBackend.allCases
    )
    func unmergeBeforeTheGroupFiredSchedulesEachCardAlone(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-04 12:00")
        let primary = try await fixture.addContact(1, lastInteracted: "2026-06-01 10:00")
        let other = try await fixture.addContact(2, lastInteracted: "2026-06-03 10:00")
        let group = try await fixture.mergeGroup(primary, with: [other])
        fixture.setNow("2026-06-09 10:00")

        try await fixture.unmergeGroup(group)

        #expect(try await fixture.cadenceRow(primary)?.scheduledFor == PassFixture.at("2026-06-09 18:00"))
        #expect(try await fixture.cadenceRow(other)?.scheduledFor == PassFixture.at("2026-06-10 18:00"))
    }
}
