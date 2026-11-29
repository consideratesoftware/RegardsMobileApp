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
}
