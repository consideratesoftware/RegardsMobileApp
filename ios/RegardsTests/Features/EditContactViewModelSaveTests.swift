import Foundation
import Testing
@testable import Regards

/// TF-09 review fixes: the form stays locked until a save finishes, a
/// refusal is announced, the channel value follows the saved card, and a
/// blocked screen reloads when the user comes back from Settings.
@MainActor
struct EditContactViewModelSaveTests {
    private static let ref = "edit-save-leia"
    private static let phone = "+15551234567"

    private static let card = ContactCard(
        givenName: "Leia", familyName: "Organa",
        phones: [ContactCard.Entry(id: "p1", labelText: "mobile", value: phone)]
    )

    private static let contact = Contact(
        systemContactRef: ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
        preferredChannel: .sms, preferredChannelValue: phone,
        phoneNumbers: [phone],
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    /// Holds a pass open until the test lets it finish.
    @MainActor
    final class HeldPass {
        var started = false
        private var continuation: CheckedContinuation<Void, Never>?

        func run() async {
            started = true
            await withCheckedContinuation { continuation = $0 }
        }

        func finish() {
            continuation?.resume()
            continuation = nil
        }
    }

    @Test("The form stays saving until the mirror write and the pass finish")
    func formStaysSavingUntilThePassFinishes() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        let held = HeldPass()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            runPass: { _ in await held.run() }
        )
        await viewModel.load()
        viewModel.givenName = "Ben"

        let first = Task { await viewModel.save() }
        while !held.started { await Task.yield() }

        #expect(viewModel.isSaving)
        viewModel.familyName = "Solo"
        #expect(await viewModel.save() == false)
        #expect(writer.receivedEdits.count == 1)

        held.finish()
        #expect(await first.value)
        #expect(viewModel.state == .form)
    }

    @Test("A field for a row the save dropped reads blank and writes nothing")
    func droppedRowBindingIsSafe() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: FakeContactsWriter(cards: [Self.ref: Self.card]),
            contacts: repositories.contacts, runPass: { _ in }
        )
        await viewModel.load()
        // A blank added row is not sent, so the saved card has 1 phone.
        viewModel.addPhone()
        viewModel.givenName = "Ben"
        #expect(viewModel.phones.count == 2)

        #expect(await viewModel.save())

        #expect(viewModel.phones.count == 1)
        #expect(viewModel.rowValue(isPhone: true, at: 1) == "")
        viewModel.setRowValue("+15550001111", isPhone: true, at: 1)
        viewModel.setRowValue("a@example.com", isPhone: false, at: 0)
        #expect(viewModel.phones.map(\.value) == [Self.phone])
        #expect(viewModel.emails.isEmpty)
        #expect(!viewModel.isDirty)

        viewModel.setRowValue("+15550002222", isPhone: true, at: 0)
        #expect(viewModel.rowValue(isPhone: true, at: 0) == "+15550002222")
    }

    @MainActor
    final class Spoken {
        var lines: [String] = []
    }

    @Test("A failed save and a blank-name refusal are announced")
    func refusalsAreAnnounced() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        let spoken = Spoken()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            runPass: { _ in }, announce: { spoken.lines.append($0) }
        )
        await viewModel.load()

        viewModel.givenName = ""
        viewModel.familyName = ""
        #expect(await viewModel.save() == false)
        #expect(spoken.lines == ["Add a first or last name."])

        viewModel.givenName = "Ben"
        writer.failSaves(with: .saveFailed)
        #expect(await viewModel.save() == false)
        #expect(spoken.lines.last == "Couldn't save to Contacts. Your changes are still here. Try again.")

        writer.setStatus(.denied)
        #expect(await viewModel.save() == false)
        #expect(spoken.lines.last == EditContactScreen.saveFailedMessage(.accessOff(.denied)))
        #expect(spoken.lines.count == 3)

        // A save that works is announced by Contact Detail, not here.
        writer.setStatus(.authorized)
        writer.failSaves(with: nil)
        #expect(await viewModel.save())
        #expect(spoken.lines.count == 3)
    }

    @Test("Coming back to a blocked screen reads the card again; a loaded form is kept")
    func returnFromSettingsReloadsABlockedScreen() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let writer = FakeContactsWriter(status: .limited, cards: [:])
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts, runPass: { _ in }
        )
        await viewModel.load()
        #expect(viewModel.state == .contactNotFound)

        // The user shares the contact in Settings and comes back.
        writer.setCard(Self.card, for: Self.ref)
        await viewModel.reloadIfBlocked()
        #expect(viewModel.state == .form)
        #expect(viewModel.givenName == "Leia")

        viewModel.givenName = "Ben"
        writer.setCard(ContactCard(givenName: "Other", familyName: ""), for: Self.ref)
        await viewModel.reloadIfBlocked()
        #expect(viewModel.givenName == "Ben")
    }
}
