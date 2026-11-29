import Foundation
import Testing
@testable import Regards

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
        let overdue = RegardsTabRoot.makeOverdueViewModel(runtime: runtime)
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
}
