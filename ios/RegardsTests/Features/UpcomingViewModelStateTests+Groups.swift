import Foundation
import Testing
@testable import Regards

// Upcoming under virtual merges (TF-10). An absorbed card keeps its fired
// cadence row as history, and Upcoming hides it: the group's row is the
// face's. Occasions stay per card until TF-12, so its birthday still shows.
extension UpcomingViewModelStateTests {
    @Test("An absorbed card's fired cadence row is hidden and its occasion row shows")
    func absorbedCardsFiredCadenceRowIsHidden() async throws {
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
        #expect(rows.contains { $0.contactId == other.id && $0.kind == .birthday })
    }
}
