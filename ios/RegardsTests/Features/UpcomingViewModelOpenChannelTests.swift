import Foundation
import Testing
@testable import Regards

/// `UpcomingViewModel.openChannel` (TF-08).
@MainActor
struct UpcomingViewModelOpenChannelTests {

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Opening a channel uses the contact's current value, not the row's")
    func openChannelUsesTheContactsCurrentValue() async throws {
        var contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: nil,
            scheduler: makeScheduler(reminders: StubReminderRepository(), contacts: contacts,
                                     interactions: interactions, clock: { Self.now }),
            interactions: interactions,
            window: ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5),
            clock: { Self.now }
        )
        await viewModel.load()
        contact.preferredChannelValue = "+14155550199"
        try await contacts.upsert(contact)
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        #expect(linker.opened.map(\.absoluteString) == ["https://wa.me/14155550199"])
        #expect(await interactions.appendedLogs().count == 1)
    }

    /// An open counts as caught up, so the same pass sync must replace the contact's pending
    /// notification with the next cycle's. Otherwise the user is reminded about someone they just
    /// messaged. Mutation: `recordInteraction` calls `deriveRows` in place of `reschedule`, so it skips
    /// the sync → the old request stays pending.
    @Test(
        "Opening a channel replaces the contact's pending notification with the next cycle's",
        arguments: RepositoryContractBackend.allCases
    )
    func openChannelReplacesThePendingRequest(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        var contact = Self.contact()
        contact.lastInteractedAt = Self.now.addingTimeInterval(-3 * 86_400)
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
        let id = "contact-\(contact.id.uuidString)-cadence"
        let before = try #require(await fake.pendingRequests().first { $0.identifier == id })
        #expect(before.fireDate < Self.now.addingTimeInterval(7 * 86_400))
        let viewModel = UpcomingViewModel(
            contacts: repositories.contacts,
            reminders: nil,
            scheduler: scheduler,
            interactions: repositories.interactions,
            window: ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5),
            clock: { Self.now }
        )
        await viewModel.load()
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        let row = try #require(
            try await repositories.reminders.fetchPending(forContact: contact.id).first { $0.kind == .cadence })
        #expect(row.scheduledFor >= Self.now.addingTimeInterval(7 * 86_400))
        let after = await fake.pendingRequests().filter { $0.identifier == id }
        #expect(after.map(\.fireDate) == [row.scheduledFor])
        #expect(await fake.cancelCalls.contains { $0.contains(id) })
        #expect(await fake.delivered.allSatisfy { $0.identifier != id })
    }

    static func contact() -> Contact {
        Contact(
            id: UUID(),
            systemContactRef: "sys-open",
            displayName: "Leia Organa",
            tracked: true,
            cadenceDays: 7,
            priorityTier: .close,
            preferredChannel: .whatsapp,
            preferredChannelValue: "+14155550140",
            lastInteractedAt: now.addingTimeInterval(-10 * 86_400)
        )
    }
}
