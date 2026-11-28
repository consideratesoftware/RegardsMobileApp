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
