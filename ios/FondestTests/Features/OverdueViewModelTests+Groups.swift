import Foundation
import Testing
@testable import Regards

// Overdue under virtual merges (TF-10, §7): one row per group, counted from
// the group's anchor. Before TF-10 each card had its own row and its own days.
extension OverdueViewModelTests {
    @Test("Overdue shows one row for a merged group, under the primary")
    func overdueShowsOneRowPerGroup() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1, lastInteracted: "2026-05-01 10:00")
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        let viewModel = fixture.overdueViewModel()

        await viewModel.load()

        #expect(viewModel.rows.map(\.contactId) == [primary.id])
    }

    /// The untracked member's 06-01 call moves the group's cycle: 06-08 is
    /// 2 days before now. The primary's own 05-01 would say 33 days.
    @Test("Overdue counts a group from the latest interaction of any card")
    func overdueUsesTheGroupAnchor() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1, lastInteracted: "2026-05-01 10:00")
        let other = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: "2026-06-01 10:00", tracked: false)
        _ = try await fixture.mergeGroup(primary, with: [other])
        let viewModel = fixture.overdueViewModel()

        await viewModel.load()

        let row = try #require(viewModel.rows.first)
        #expect(viewModel.rows.count == 1)
        #expect(row.contactId == primary.id)
        #expect(row.overdueDays == 2)
    }
}
