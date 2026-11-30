import Foundation
import Testing
@testable import Fondest

/// TF-08's default-channel change runs a full pass. A channel is not part of
/// any reminder row or notification text, so that pass's sync must leave
/// every pending OS request as it was: no cancel and no add.
@MainActor
struct DefaultChannelNotificationTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let phone = "+14155550100"

    /// Mutation: in `syncNotifications`, the cancel filter keeps every pending
    /// future request (`|| $0.fireDate > now` after the `futureById` check) →
    /// the change cancels every pending request.
    @Test(
        "Changing the default channel leaves pending notifications alone",
        arguments: RepositoryContractBackend.allCases
    )
    func changingTheDefaultLeavesPendingRequestsAlone(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let contact = Contact(
            systemContactRef: "dc-notify", displayName: "Ann Default", tracked: true, cadenceDays: 7,
            preferredChannel: .sms, preferredChannelValue: Self.phone, phoneNumbers: [Self.phone],
            lastInteractedAt: Self.now.addingTimeInterval(-3 * 86_400), createdAt: Self.now
        )
        try await repositories.contacts.upsert(contact)
        let fake = ScriptedNotifications(status: .authorized, clock: { Self.now })
        let scheduler = SchedulingPass(
            reminders: repositories.reminders,
            contacts: repositories.contacts,
            interactions: repositories.interactions,
            window: FixedReminderWindowRepository(),
            occasions: { _ in [] },
            notifications: fake,
            clock: { Self.now }
        )
        try await scheduler.runFull()
        let before = await fake.pendingRequests()
        #expect(before.contains { $0.identifier == "contact-\(contact.id.uuidString)-cadence" })
        let (schedules, cancels) = (await fake.scheduleCalls.count, await fake.cancelCalls.count)
        let viewModel = DefaultChannelViewModel(
            profile: repositories.profile,
            contacts: repositories.contacts,
            reschedule: { try await scheduler.runFull() }
        )
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp))

        #expect(try await repositories.contacts.fetch(id: contact.id)?.preferredChannel == .whatsapp)
        #expect(await fake.pendingRequests() == before)
        #expect(await fake.scheduleCalls.count == schedules)
        #expect(await fake.cancelCalls.count == cancels)
    }
}
