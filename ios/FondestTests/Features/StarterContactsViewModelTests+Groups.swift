import Foundation
import Testing
@testable import Regards

// The Settings picker under virtual merges (TF-10). A card merged into
// another card's group follows the primary's tracking, so it is not offered.
// Onboarding passes no groups and offers every active card.
extension StarterContactsViewModelTests {
    @Test("The Settings picker hides an absorbed card and onboarding offers every card")
    func pickerHidesAbsorbedCards() async throws {
        let mocks = MockRepositories(now: MockRepositories.defaultNow, includeMergedFixture: true)
        let settings = StarterContactsViewModel(
            contacts: mocks.contacts, groups: mocks.groups, announce: { _ in }, onSaved: { _ in })
        let onboarding = StarterContactsViewModel(contacts: mocks.contacts, announce: { _ in }, onSaved: { _ in })

        await settings.load()
        await onboarding.load()

        let offered = settings.contacts.map(\.systemContactRef)
        #expect(offered.contains("sys-luke"))
        #expect(!offered.contains("ui-test-luke-duplicate"))
        #expect(onboarding.contacts.map(\.systemContactRef).contains("ui-test-luke-duplicate"))
        #expect(settings.contacts.count == onboarding.contacts.count - 1)
    }
}
