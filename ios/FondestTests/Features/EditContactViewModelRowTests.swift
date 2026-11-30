import Foundation
import Testing
@testable import Fondest

/// TF-09 (R17, R51): the form's row controls (Add phone, Add email, a
/// cleared row) reach the writer as the right edit, a save changes nothing
/// the user didn't edit, and the other states a load can end in. Its own
/// file because `EditContactViewModelTests` is near SwiftLint's body limit.
@MainActor
struct EditContactViewModelRowTests {
    private static let ref = "edit-row-leia"
    private static let phone = "+15551234567"
    private static let secondPhone = "+15557654321"
    private static let email = "leia@example.com"

    private static let card = ContactCard(
        givenName: "Leia", familyName: "Organa",
        phones: [
            ContactCard.Entry(id: "p1", label: "_$!<Mobile>!$_", labelText: "mobile", value: phone),
            ContactCard.Entry(id: "p2", label: "_$!<Home>!$_", labelText: "home", value: secondPhone),
        ],
        emails: [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
    )

    /// A chosen channel, a non-default cadence and notes, so a leak into any
    /// of them shows.
    private static let contact = Contact(
        systemContactRef: ref, displayName: "Leia Organa", tracked: true, cadenceDays: 21,
        preferredChannel: .signal, preferredChannelValue: phone, preferredChannelIsChosen: true,
        phoneNumbers: [phone, secondPhone], emailAddresses: [email],
        notes: "Likes tea.",
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    private static let bystander = Contact(
        systemContactRef: "edit-row-han", displayName: "Han Solo", tracked: true, cadenceDays: 7,
        preferredChannel: .email, preferredChannelValue: "han@example.com",
        phoneNumbers: ["+15550009999"], emailAddresses: ["han@example.com"],
        notes: "Owes a favor.",
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    private static func loaded(
        _ writer: FakeContactsWriter = FakeContactsWriter(cards: [ref: card])
    ) async throws -> (EditContactViewModel, FakeContactsWriter, RepositoryContractRepositories) {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(contact)
        try await repositories.contacts.upsert(bystander)
        let viewModel = EditContactViewModel(
            contact: contact, writer: writer, contacts: repositories.contacts,
            profile: repositories.profile, runPass: { _ in })
        await viewModel.load()
        return (viewModel, writer, repositories)
    }

    @Test("Add phone then a typed number sends an add and nothing else")
    func addedPhoneSendsOnlyAnAdd() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.addPhone()
        #expect(!viewModel.isDirty, "A blank new row is not a change.")
        #expect(viewModel.phones.count == 3)

        viewModel.phones[2].value = " +15550003333 "
        #expect(await viewModel.save())

        #expect(writer.receivedEdits.map(\.edit) == [ContactCardEdit(phones: [.add(value: "+15550003333")])])
    }

    @Test("Add email then a typed address sends an add on emails only")
    func addedEmailSendsOnlyAnAdd() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.addEmail()
        viewModel.emails[1].value = "leia@alderaan.example"

        #expect(await viewModel.save())

        #expect(writer.receivedEdits.map(\.edit) == [
            ContactCardEdit(emails: [.add(value: "leia@alderaan.example")]),
        ])
    }

    @Test("Clearing one phone removes only that phone and keeps the other")
    func clearedPhoneSendsARemoveForThatPhone() async throws {
        let (viewModel, writer, repositories) = try await Self.loaded()
        viewModel.phones[1].value = ""

        #expect(await viewModel.save())

        #expect(writer.receivedEdits.map(\.edit) == [ContactCardEdit(phones: [.remove(id: "p2")])])
        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.phoneNumbers == [Self.phone])
    }

    @Test("Editing an email sends an email change and leaves names and phones out")
    func emailEditSendsOnlyEmails() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.emails[0].value = "organa@example.com"

        #expect(await viewModel.save())

        let sent = try #require(writer.receivedEdits.first?.edit)
        #expect(sent == ContactCardEdit(emails: [.change(id: "e1", value: "organa@example.com")]))
        #expect(sent.givenName == nil && sent.familyName == nil && sent.phones == nil)
    }

    @Test("A rename leaves the other contact, and this contact's channel choice, cadence and notes alone")
    func renameChangesNothingElseInTheMirror() async throws {
        let (viewModel, _, repositories) = try await Self.loaded()
        viewModel.givenName = "Ben"

        #expect(await viewModel.save())

        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.displayName == "Ben Organa")
        #expect(stored.preferredChannel == .signal)
        #expect(stored.preferredChannelIsChosen)
        #expect(stored.preferredChannelValue == Self.phone)
        #expect(stored.cadenceDays == 21)
        #expect(stored.notes == "Likes tea.")
        #expect(stored.tracked)
        let other = try #require(try await repositories.contacts.fetch(id: Self.bystander.id))
        #expect(other == Self.bystander)
    }

    @Test("A refused save changes neither the mirror nor the other contact")
    func refusedSaveLeavesTheMirrorAlone() async throws {
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        writer.failSaves(with: .contactNotFound)
        let (viewModel, _, repositories) = try await Self.loaded(writer)
        viewModel.givenName = "Ben"

        #expect(await viewModel.save() == false)

        #expect(viewModel.state == .saveFailed(.contactNotFound))
        #expect(try await repositories.contacts.fetch(id: Self.contact.id) == Self.contact)
        #expect(try await repositories.contacts.fetch(id: Self.bystander.id) == Self.bystander)
    }

    @Test("A card read that fails for another reason shows Try again, and a retry loads")
    func loadFailureOffersARetry() async throws {
        let writer = FailingFirstReadWriter(card: Self.card, identifier: Self.ref)
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            profile: repositories.profile, runPass: { _ in })

        await viewModel.load()
        #expect(viewModel.state == .loadFailed)

        await viewModel.load()
        #expect(viewModel.state == .form)
        #expect(viewModel.givenName == "Leia")
    }
}

/// Fails the first card read with a non-access error, then serves the card.
private final class FailingFirstReadWriter: ContactsWriting, @unchecked Sendable {
    private struct ReadFailure: Error {}
    private let lock = NSLock()
    private var failed = false
    private let card: ContactCard
    private let identifier: String

    init(card: ContactCard, identifier: String) {
        self.card = card
        self.identifier = identifier
    }

    func authorization() async -> ContactsAuthorizationStatus { .authorized }
    func requestAccess() async throws -> ContactsAuthorizationStatus { .authorized }

    func fetchCard(identifier: String) async throws -> ContactCard? {
        let shouldFail = lock.withLock { () -> Bool in
            defer { failed = true }
            return !failed
        }
        if shouldFail { throw ReadFailure() }
        return identifier == self.identifier ? card : nil
    }

    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard { card }
}
