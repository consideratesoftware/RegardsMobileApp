import Foundation
import Testing
@testable import Fondest

// The group anchor (TF-10): the pass, Overdue and Contact Detail all count a
// face from the latest interaction across its cards, whichever card has it.
extension NeverContactedAnchorParityTests {
    enum NewestCard: String, CaseIterable, Sendable { case face, member }

    @Test("A group face counts from the member max on the pass and the screens", arguments: NewestCard.allCases)
    func groupFaceUsesTheMemberMaxOnBothSides(newest: NewestCard) async throws {
        let fixture = try await PassFixture(backend: .grdb, now: "2026-06-20 10:00")
        let (older, newer) = ("2026-05-01 10:00", "2026-06-05 10:00")
        let primary = try await fixture.addContact(1, lastInteracted: newest == .face ? newer : older)
        let other = try await fixture.addContact(2, lastInteracted: newest == .member ? newer : older)
        _ = try await fixture.mergeGroup(primary, with: [other])

        // The pass's cycle is the newest date plus 7 days.
        let row = try #require(try await fixture.row(fixture.cadenceID(primary)))
        #expect(row.firedCycle == PassFixture.at("2026-06-12 10:00"))
        let overdue = fixture.overdueViewModel()
        await overdue.load()
        let detail = fixture.detailViewModel(other)
        await detail.load()

        #expect(overdue.rows.map(\.contactId) == [primary.id])
        #expect(overdue.rows.first?.overdueDays == 8)
        #expect(detail.overdueSummary.isOverdue)
        #expect(detail.overdueSummary.days == 8)
    }
}
