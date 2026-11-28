import Foundation
import Testing
import UserNotifications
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

    /// End to end: requests built by the real planner and the adapter's `makeRequest`, decoded by the
    /// adapter's response decoder, then routed. A single-contact request names its contact; a digest
    /// names nobody and lands on the Overdue root.
    /// Mutation: `makeRequest` writes the contact id under another `userInfo` key → the single-contact
    /// tap decodes to `.opened(nil)`.
    @Test(
        "A tap on a request the planner built routes as the planner meant",
        arguments: RepositoryContractBackend.allCases
    )
    func plannedRequestsRouteThroughTheResponseDecoder(backend: RepositoryContractBackend) async throws {
        let harness = try await Helpers.readyHarness(backend: backend)
        let single = try await Helpers.seed(harness, id: 644, suffix: "tap-single")
        let first = try await Helpers.seed(harness, id: 645, suffix: "tap-digest-a")
        let second = try await Helpers.seed(harness, id: 646, suffix: "tap-digest-b")
        let slot = Helpers.now.addingTimeInterval(86_400)
        func cadenceRow(_ contact: Contact, at date: Date) -> ScheduledReminder {
            ScheduledReminder(
                id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence), contactId: contact.id,
                kind: .cadence, scheduledFor: date, osNotificationId: "contact-\(contact.id.uuidString)-cadence")
        }
        let rows = [cadenceRow(single, at: slot.addingTimeInterval(3_600)), cadenceRow(first, at: slot),
                    cadenceRow(second, at: slot)]
        let names = Dictionary(uniqueKeysWithValues: [single, first, second].map { ($0.id, $0.displayName) })
        let requests = SchedulingPass.notificationRequests(for: rows, names: names)
        let singleRequest = try #require(requests.first { $0.kind == .cadence(contactId: single.id) })
        let digest = try #require(requests.first { $0.kind == .digest })

        for (request, expected) in [(singleRequest, Optional(single.id)), (digest, nil)] {
            let built = UserNotificationsAdapter.makeRequest(request, now: Helpers.now)
            let action = UserNotificationsAdapter.action(
                identifier: UNNotificationDefaultActionIdentifier, userInfo: built.content.userInfo)
            #expect(action == .opened(expected))
            let router = RegardsIntentRouter()
            await harness.launch.handleNotificationAction(try #require(action), router: router)
            let routed = try #require(router.request)
            #expect(routed.tab == .overdue)
            #expect(routed.contactId == expected)
        }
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
