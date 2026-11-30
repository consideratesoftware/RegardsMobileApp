import Foundation
import Testing
@testable import Fondest

@MainActor
struct FondestIntentRouterTests {
    @Test("Repeated requests for the same tab retain distinct identities")
    func repeatedRequestsStayObservable() throws {
        let router = FondestIntentRouter()

        router.submit(.contacts)
        let first = try #require(router.request)

        router.submit(.contacts)
        let second = try #require(router.request)

        #expect(first.tab == .contacts)
        #expect(second.tab == .contacts)
        #expect(first.id != second.id)
        router.consume(second.id)
    }

    @Test("Only the current request can be consumed")
    func consumeUsesRequestIdentity() throws {
        let router = FondestIntentRouter()

        router.submit(.upcoming)
        let request = try #require(router.request)

        router.consume(UUID())
        #expect(router.request == request)

        router.consume(request.id)
        #expect(router.request == nil)
    }

    @available(iOS 26.0, *)
    @Test("The App Intent routes every public section without personal data")
    func appIntentRoutesPublicSections() async throws {
        #expect(OpenFondestSectionIntent.supportedModes == .foreground(.immediate))
        #expect(FondestTab.allCases == [.overdue, .upcoming, .contacts, .settings])

        for tab in FondestTab.allCases {
            let intent = OpenFondestSectionIntent()
            intent.section = tab

            _ = try await intent.perform()
            let submitted = try #require(
                FondestIntentRouter.shared.lastSubmittedRequest
            )
            #expect(submitted.tab == tab)
            if let pending = FondestIntentRouter.shared.request {
                FondestIntentRouter.shared.consume(pending.id)
            }
        }

        #expect(FondestIntentRouter.shared.request == nil)
    }

    @Test("Opening a section resets only that tab to its root")
    func openSectionResetsRequestedPath() {
        let navigation = FondestNavigationState(selected: .contacts)
        navigation.overduePath.append(UUID())
        navigation.contactsPath.append(UUID())
        navigation.contactsSearchText = "no matches"

        navigation.openRoot(.contacts)

        #expect(navigation.selected == .contacts)
        #expect(navigation.contactsPath.isEmpty)
        #expect(navigation.contactsSearchText.isEmpty)
        #expect(navigation.overduePath.count == 1)
    }

    @Test("Repeated same-tab requests still return to the section root")
    func repeatedSameTabRequestReturnsToRoot() {
        let navigation = FondestNavigationState(selected: .settings)

        navigation.settingsPath.append(FondestSettingsRoute.transparency)
        navigation.openRoot(.settings)
        #expect(navigation.settingsPath.isEmpty)

        navigation.settingsPath.append(FondestSettingsRoute.reminderWindows)
        navigation.openRoot(.settings)
        #expect(navigation.selected == .settings)
        #expect(navigation.settingsPath.isEmpty)
    }

    @Test("Opening with a contact resets Overdue and pushes that contact")
    func openWithContactResetsOverdueAndPushesIt() throws {
        let navigation = FondestNavigationState(selected: .settings)
        navigation.overduePath.append(UUID())
        navigation.overduePath.append(UUID())
        let router = FondestIntentRouter()
        router.submit(.overdue, contactId: UUID())
        let request = try #require(router.request)

        navigation.open(request)

        #expect(navigation.selected == .overdue)
        #expect(navigation.overduePath.count == 1)
    }

    @Test("Opening without a contact leaves Overdue at its root")
    func openWithoutContactShowsOverdueRoot() throws {
        let navigation = FondestNavigationState(selected: .settings)
        navigation.overduePath.append(UUID())
        let router = FondestIntentRouter()
        router.submit(.overdue)

        navigation.open(try #require(router.request))

        #expect(navigation.selected == .overdue)
        #expect(navigation.overduePath.isEmpty)
    }
}
