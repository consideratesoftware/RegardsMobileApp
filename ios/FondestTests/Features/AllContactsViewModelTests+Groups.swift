import Foundation
import Testing
@testable import Fondest

// The "merged" tag in All Contacts (TF-10, §10 item 3). Cards stay
// individual; a card is tagged when another active card shares its group.
extension AllContactsViewModelTests {
    /// The mock Leia group's other card is archived, so Leia has no tag. The
    /// merged fixture groups the 2 Luke cards, so both have one.
    @Test("The merged tag shows only when another active card shares the group")
    func mergedTagShowsOnlyWithAnotherActiveCard() async throws {
        let mocks = MockRepositories(now: MockRepositories.defaultNow, includeMergedFixture: true)
        let viewModel = AllContactsViewModel(contacts: mocks.contacts, clock: { MockRepositories.defaultNow })

        await viewModel.load()

        let tagged = viewModel.contacts.filter { viewModel.mergedContactIds.contains($0.id) }
        #expect(tagged.map(\.systemContactRef).sorted() == ["sys-luke", "ui-test-luke-duplicate"])
        #expect(viewModel.contacts.contains { $0.systemContactRef == "sys-leia" })
        #expect(viewModel.contacts.count == 11, "Both Luke cards keep their own rows.")
    }

    @Test("Without the merged fixture no card is tagged")
    func noTagWithoutASecondActiveCard() async throws {
        let mocks = MockRepositories(now: MockRepositories.defaultNow)
        let viewModel = AllContactsViewModel(contacts: mocks.contacts, clock: { MockRepositories.defaultNow })

        await viewModel.load()

        #expect(viewModel.mergedContactIds.isEmpty)
    }
}
