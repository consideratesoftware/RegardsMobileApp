import Foundation
import Testing
@testable import Fondest

/// `OverdueViewModel.openChannel` (TF-08), mirroring the Upcoming and
/// Contact Detail cases, plus the announcement a successful open posts.
@MainActor
struct OverdueViewModelOpenChannelTests {

    nonisolated static let now = OverdueViewModelActionTests.now

    private static func contact(archivedAt: Date? = nil) -> Contact {
        var contact = OverdueViewModelActionTests.overdueContact(
            lastInteractedAt: now.addingTimeInterval(-30 * 86_400)
        )
        contact.archivedAt = archivedAt
        return contact
    }

    @Test("Opening a channel uses the contact's current value, not the row's")
    func openChannelUsesTheContactsCurrentValue() async throws {
        var contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = OverdueViewModelActionTests.viewModel(contacts: contacts, interactions: interactions)
        await viewModel.load()
        contact.preferredChannelValue = "+14155550199"
        try await contacts.upsert(contact)
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        #expect(linker.opened.map(\.absoluteString) == ["https://wa.me/14155550199"])
        #expect(await interactions.appendedLogs().count == 1)
    }

    @Test("A contact archived at open time shows the missing-contact alert and opens nothing")
    func archivedContactDoesNotOpen() async throws {
        let contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = OverdueViewModelActionTests.viewModel(contacts: contacts, interactions: interactions)
        await viewModel.load()
        var archived = contact
        archived.archivedAt = Self.now
        try await contacts.upsert(archived)
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == .missingContact)
        #expect(linker.opened.isEmpty)
        #expect(await interactions.appendedLogs().isEmpty)
    }

    @Test("A record failure after the open shows the could-not-log alert")
    func recordFailureShowsTheAlert() async throws {
        let contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let viewModel = OverdueViewModelActionTests.viewModel(
            contacts: contacts, interactions: StubInteractionRepository.failing()
        )
        await viewModel.load()
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert?.title == "Couldn't log this")
        #expect(linker.opened.count == 1)
    }

    @Test("A successful open removes the row from the list")
    func successfulOpenRemovesTheRow() async throws {
        let contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let viewModel = OverdueViewModelActionTests.viewModel(contacts: contacts)
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        #expect(viewModel.rows.isEmpty)
    }

    @Test("A successful open posts one announcement; a call channel posts none")
    func successfulOpenAnnounces() async {
        let recorder = AnnouncementRecorder()
        let announcer = RowActionAnnouncer()
        let message = ChannelAction.openedAnnouncement(channel: .whatsapp, name: "Leia Organa")
        #expect(message == "Opened WhatsApp for Leia Organa. Marked caught up")
        #expect(ChannelAction.openedAnnouncement(channel: .phoneCall, name: "Leia Organa") == nil)

        announcer.fire(
            message ?? "",
            effects: RowActionAccessibilityEffects(
                announce: { recorder.announcements.append($0) },
                didFocus: {}
            ),
            focus: {}
        )

        let settled = await waitUntil { recorder.announcements.count == 1 }
        #expect(settled)
        #expect(recorder.announcements == ["Opened WhatsApp for Leia Organa. Marked caught up"])
    }
}

@MainActor
private final class AnnouncementRecorder {
    var announcements: [String] = []
}
