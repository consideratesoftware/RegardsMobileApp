import Foundation
import Testing
@testable import Regards

// Upcoming under virtual merges (TF-10, TF-12). An absorbed card keeps its
// fired rows as history, and Upcoming hides them: the group's cadence and
// occasion rows are the face's.
extension UpcomingViewModelStateTests {
    /// Fails on old code: the absorbed card's own birthday row showed under its name.
    @MainActor
    @Test("An absorbed card's occasion row shows under the face, and its fired cadence row is hidden")
    func absorbedCardsOccasionRowShowsUnderTheFace() async throws {
        let otherId = try contractUUID(7_002)
        let fixture = try await PassFixture(backend: .grdb, now: "2026-06-10 18:30", occasions: { contacts in
            contacts.filter { $0.id == otherId }
                .map { ContactOccasion(contactId: $0.id, kind: .birthday, monthDay: MonthDay(month: 6, day: 12)) }
        })
        let other = try await fixture.addContact(2)
        try await fixture.pass.runFull()
        #expect(try await fixture.row(fixture.cadenceID(other))?.state == .fired, "Setup: fired today.")
        let primary = try await fixture.addContact(1, lastInteracted: "2026-06-05 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        let viewModel = fixture.upcomingViewModel()

        await viewModel.load()

        let rows = viewModel.groups.flatMap(\.rows)
        #expect(rows.filter { $0.kind == .cadence }.map(\.contactId) == [primary.id])
        let birthdays = rows.filter { $0.kind == .birthday }
        #expect(birthdays.map(\.contactId) == [primary.id])
        #expect(birthdays.map(\.name) == [primary.displayName])
    }
}
