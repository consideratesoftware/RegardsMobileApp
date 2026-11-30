import Foundation
import Testing
@testable import Fondest

// A merge from Merge Duplicates reaches Overdue through the snapshot stream,
// with no second `load()` (TF-10). The duplicate fixture's 2 Luke cards are
// both overdue before the merge.
extension AppRuntimeTests {
    @Test("Overdue drops the absorbed card after a merge with no second load")
    @MainActor
    func overdueFollowsAMergeWithoutALoad() async throws {
        let runtime = AppRuntime.makeMock(includeDuplicateFixture: true)
        let cast = try await runtime.environment.contacts.fetchAll()
        let luke = try #require(cast.first { $0.systemContactRef == "sys-luke" })
        let duplicate = try #require(cast.first { $0.systemContactRef == "ui-test-luke-duplicate" })
        let overdue = FondestTabRoot.makeOverdueViewModel(runtime: runtime)
        await overdue.load()
        #expect(overdue.rows.contains { $0.contactId == duplicate.id }, "Setup: both Luke cards are overdue.")

        let group = ContactGroup(
            displayName: luke.displayName, primaryContactId: luke.id,
            createdAt: MockRepositories.defaultNow, createdBy: .suggestionAccepted)
        let (groups, memberIds) = (runtime.environment.groups, [luke.id, duplicate.id])
        try await runtime.scheduler.regroup { try await groups.merge(group, memberIds: memberIds) }

        let left = await waitUntil { !overdue.rows.contains { $0.contactId == duplicate.id } }
        #expect(left, "The absorbed card leaves Overdue from the snapshot emission alone.")
        #expect(overdue.rows.contains { $0.contactId == luke.id })
    }

    /// MUST 1 through the real composition: the 2 overdue Luke cards, merged
    /// from Merge Duplicates, have one cadence row and one OS request. The
    /// rest of the cast is untracked first, so the only cadence requests are
    /// the pair's (2 cards due at one slot share a digest request).
    @Test("A merge through the factory leaves the pair one reminder")
    @MainActor
    func mergeThroughTheFactoryGivesOneReminder() async throws {
        let now = MockRepositories.defaultNow
        let notifications = DebugNotificationScheduling(status: .authorized, clock: { now })
        let runtime = AppRuntime.makeMock(includeDuplicateFixture: true, notifications: notifications)
        let cast = try await runtime.environment.contacts.fetchAll()
        let luke = try #require(cast.first { $0.systemContactRef == "sys-luke" })
        let duplicate = try #require(cast.first { $0.systemContactRef == "ui-test-luke-duplicate" })
        let pair = [luke.id, duplicate.id]
        for card in cast where !pair.contains(card.id) && card.tracked {
            _ = try await runtime.environment.contacts.updateTracking(id: card.id, cadenceDays: nil)
        }
        func pairCadenceRows() async throws -> [ScheduledReminder] {
            try await runtime.environment.reminders.fetchSchedule().reminders
                .filter { pair.contains($0.contactId) && $0.kind == .cadence }
                .filter { [.pending, .fired].contains($0.state) }
        }
        func cadenceRequests() async -> [ReminderNotificationRequest] {
            await notifications.pendingRequests().filter { request in
                if case .occasion = request.kind { return false }
                return true
            }
        }
        try await runtime.scheduler.runFull()
        #expect(try await pairCadenceRows().count == 2, "Setup: both Luke cards are scheduled.")
        #expect(
            await cadenceRequests().map(\.body) == ["Luke Skywalker and Luke Skywalker are overdue."],
            "Setup: both Luke cards are in one digest."
        )
        let viewModel = FondestTabRoot.makeMergeDuplicatesViewModel(runtime: runtime)
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first {
            $0.id == MergeDuplicatesViewModel.pairKey(luke.id, duplicate.id)
        })
        viewModel.setPrimary(for: candidate.id, isA: candidate.a.contactId == luke.id)

        #expect(await viewModel.merge(candidateId: candidate.id))

        #expect(try await pairCadenceRows().map(\.contactId) == [luke.id])
        #expect(await cadenceRequests().map(\.identifier) == ["contact-\(luke.id.uuidString)-cadence"])
    }
}
