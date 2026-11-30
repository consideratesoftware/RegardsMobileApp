import Foundation
import Testing
@testable import Fondest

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
            profile: repositories.profile,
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

    /// TF-12: the save writes the given name into the mirror with the display
    /// name, so the next notification uses the new first name.
    @Test("An edited first name refreshes the stored given name")
    func editedFirstNameRefreshesTheGivenName() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: FakeContactsWriter(cards: [Self.ref: Self.card]),
            contacts: repositories.contacts, profile: repositories.profile, runPass: { _ in }
        )
        await viewModel.load()
        viewModel.givenName = "Lea"

        #expect(await viewModel.save())

        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.givenName == "Lea")
        #expect(stored.displayName == "Lea Organa")
    }

    @Test("A field for a row the save dropped reads blank and writes nothing")
    func droppedRowBindingIsSafe() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: FakeContactsWriter(cards: [Self.ref: Self.card]),
            contacts: repositories.contacts, profile: repositories.profile, runPass: { _ in }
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
            profile: repositories.profile,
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
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            profile: repositories.profile, runPass: { _ in }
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

    // MARK: - Channel value after an edit

    private static func saved(
        _ contact: Contact,
        card: ContactCard,
        defaultChannel: Channel = .sms,
        edit: (EditContactViewModel) -> Void
    ) async throws -> Contact {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(contact)
        var profile = try await repositories.profile.fetch()
        profile.defaultChannel = defaultChannel
        try await repositories.profile.save(profile)
        let viewModel = EditContactViewModel(
            contact: contact, writer: FakeContactsWriter(cards: [contact.systemContactRef: card]),
            contacts: repositories.contacts, profile: repositories.profile, runPass: { _ in }
        )
        await viewModel.load()
        edit(viewModel)
        #expect(await viewModel.save())
        return try #require(try await repositories.contacts.fetch(id: contact.id))
    }

    @Test("Adding the first phone fills an empty channel value")
    func addingAPhoneFillsAnEmptyChannelValue() async throws {
        let nameOnly = Contact(
            systemContactRef: Self.ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
            preferredChannel: .sms, preferredChannelValue: "",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
        let stored = try await Self.saved(nameOnly, card: ContactCard(givenName: "Leia", familyName: "Organa")) {
            $0.addPhone()
            $0.phones[0].value = Self.phone
        }
        #expect(stored.phoneNumbers == [Self.phone])
        #expect(stored.preferredChannel == .sms)
        #expect(stored.preferredChannelValue == Self.phone)
        #expect(!stored.preferredChannelIsChosen)
    }

    @Test("Removing the only phone moves a chosen SMS to the email and clears the chosen mark")
    func removingTheOnlyPhoneMovesAChosenChannel() async throws {
        let email = "leia@example.com"
        let chosen = Contact(
            systemContactRef: Self.ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
            preferredChannel: .sms, preferredChannelValue: Self.phone, preferredChannelIsChosen: true,
            phoneNumbers: [Self.phone], emailAddresses: [email],
            createdAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
        var card = Self.card
        card.emails = [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
        let stored = try await Self.saved(chosen, card: card) { $0.phones[0].value = "" }
        #expect(stored.phoneNumbers.isEmpty)
        #expect(stored.preferredChannel == .email)
        #expect(stored.preferredChannelValue == email)
        #expect(!stored.preferredChannelIsChosen)
    }

    @Test("Removing every phone and email clears a chosen channel's mark")
    func removingEverythingClearsTheChosenMark() async throws {
        var chosen = Self.contact
        chosen.preferredChannelIsChosen = true
        let stored = try await Self.saved(chosen, card: Self.card) { $0.phones[0].value = "" }
        #expect(stored.preferredChannel == .sms)
        #expect(stored.preferredChannelValue == "")
        #expect(!stored.preferredChannelIsChosen)
    }

    @Test("A chosen channel the card still fills keeps its mark and follows the new number")
    func chosenChannelFollowsANewNumber() async throws {
        var chosen = Self.contact
        chosen.preferredChannel = .whatsapp
        chosen.preferredChannelIsChosen = true
        let stored = try await Self.saved(chosen, card: Self.card) { $0.phones[0].value = "+15550001111" }
        #expect(stored.preferredChannel == .whatsapp)
        #expect(stored.preferredChannelValue == "+15550001111")
        #expect(stored.preferredChannelIsChosen)
    }

    @Test("An unchosen channel follows the default channel when an edit swaps the email for a phone")
    func unchosenChannelFollowsTheDefault() async throws {
        let email = "leia@example.com"
        // The importer's fallback for an email-only card under any default.
        let emailOnly = Contact(
            systemContactRef: Self.ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
            preferredChannel: .email, preferredChannelValue: email,
            emailAddresses: [email],
            createdAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
        let card = ContactCard(
            givenName: "Leia", familyName: "Organa",
            emails: [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
        )
        let stored = try await Self.saved(emailOnly, card: card, defaultChannel: .whatsapp) {
            $0.emails[0].value = ""
            $0.addPhone()
            $0.phones[0].value = Self.phone
        }
        #expect(stored.preferredChannel == .whatsapp)
        #expect(stored.preferredChannelValue == Self.phone)
        #expect(!stored.preferredChannelIsChosen)
    }

    @Test("A chosen channel the card can no longer fill takes the default channel's derivation")
    func chosenChannelFallsBackToTheDefault() async throws {
        let email = "leia@example.com"
        let chosen = Contact(
            systemContactRef: Self.ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
            preferredChannel: .whatsapp, preferredChannelValue: Self.phone, preferredChannelIsChosen: true,
            phoneNumbers: [Self.phone], emailAddresses: [email],
            createdAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
        var card = Self.card
        card.emails = [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
        let stored = try await Self.saved(chosen, card: card, defaultChannel: .facetime) { $0.phones[0].value = "" }
        #expect(stored.preferredChannel == .facetime)
        #expect(stored.preferredChannelValue == email)
        #expect(!stored.preferredChannelIsChosen)
    }
}
