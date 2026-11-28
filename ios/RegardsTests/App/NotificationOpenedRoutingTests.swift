import Foundation
import Testing
@testable import Regards

/// TF-08 slice 2. The default tap on a delivered notification only routes.
/// Each test calls the handler directly with a fresh router, so none shares
/// `RegardsIntentRouter.shared`.
@MainActor
struct NotificationOpenedRoutingTests {
    typealias Helpers = NotificationActionHandlingTests

    /// A default tap only routes. These call the handler directly with a fresh
    /// router, so no test shares `RegardsIntentRouter.shared`.
    @Test(
        "A default tap on an active contact's notification routes to its detail in Overdue",
        arguments: RepositoryContractBackend.allCases
    )
    func openedForAnActiveContactRoutesToItsDetail(backend: RepositoryContractBackend) async throws {
        let harness = try await Helpers.readyHarness(backend: backend)
        let contact = try await Helpers.seed(harness, id: 640, suffix: "opened")
        let router = RegardsIntentRouter()

        await harness.launch.handleNotificationAction(.opened(contact.id), router: router)

        let request = try #require(router.request)
        #expect(request.tab == .overdue)
        #expect(request.contactId == contact.id)
    }

    @Test(
        "A default tap for a missing or archived contact routes to the Overdue root",
        arguments: RepositoryContractBackend.allCases
    )
    func openedForAMissingOrArchivedContactRoutesToOverdue(backend: RepositoryContractBackend) async throws {
        let harness = try await Helpers.readyHarness(backend: backend)
        let archived = try await Helpers.seed(harness, id: 641, suffix: "opened-archived", archivedAt: Helpers.now)
        let missing = try contractUUID(642)

        for id in [archived.id, missing] {
            let router = RegardsIntentRouter()
            await harness.launch.handleNotificationAction(.opened(id), router: router)
            let request = try #require(router.request)
            #expect(request.tab == .overdue)
            #expect(request.contactId == nil)
        }
    }

    @Test("A digest tap, which names no contact, routes to the Overdue root")
    func openedDigestRoutesToOverdue() async throws {
        let harness = try await Helpers.readyHarness(backend: .grdb)
        let router = RegardsIntentRouter()

        await harness.launch.handleNotificationAction(.opened(nil), router: router)

        let request = try #require(router.request)
        #expect(request.tab == .overdue)
        #expect(request.contactId == nil)
    }

    @Test(
        "A default tap writes no interaction, snooze or contact change",
        arguments: RepositoryContractBackend.allCases
    )
    func openedWritesNothing(backend: RepositoryContractBackend) async throws {
        let harness = try await Helpers.readyHarness(backend: backend)
        let contact = try await Helpers.seed(harness, id: 643, suffix: "opened-writes")
        let router = RegardsIntentRouter()

        await harness.launch.handleNotificationAction(.opened(contact.id), router: router)

        try await Helpers.expectUntouched(harness, contact)
        #expect(try await harness.scheduler.pendingSnoozeDate(contactId: contact.id) == nil)
    }

    @Test("A default tap before the app is ready is dropped")
    func openedBeforeReadyIsDropped() async throws {
        let harness = try await Helpers.harness(backend: .grdb, onboarded: false)
        await harness.launch.start()
        #expect(harness.launch.phase == .onboarding)
        let router = RegardsIntentRouter()

        await harness.launch.handleNotificationAction(.opened(nil), router: router)

        #expect(router.request == nil)
    }
}
