import Foundation
import Testing
@testable import Regards

/// Runs `onFetch` inside the profile read, which the Edit Contact mirror
/// refresh makes after it reads the contact and before it writes it.
private struct InterposingProfile: UserProfileRepository {
    let wrapped: any UserProfileRepository
    let onFetch: @Sendable () async throws -> Void

    func fetch() async throws -> UserProfile {
        try await onFetch()
        return try await wrapped.fetch()
    }

    func save(_ profile: UserProfile) async throws { try await wrapped.save(profile) }
}

/// Holds every `save` on `gate` before it reaches the wrapped writer.
private struct HeldSaveWriter: ContactsWriting {
    let wrapped: FakeContactsWriter
    let gate: AsyncGate

    func authorization() async -> ContactsAuthorizationStatus { await wrapped.authorization() }
    func requestAccess() async throws -> ContactsAuthorizationStatus { try await wrapped.requestAccess() }
    func fetchCard(identifier: String) async throws -> ContactCard? {
        try await wrapped.fetchCard(identifier: identifier)
    }
    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard {
        await gate.wait()
        return try await wrapped.save(identifier: identifier, edit: edit)
    }
}

/// TF-09 review fixes: writes that land while an Edit Contact save is in
/// flight.
@MainActor
struct EditContactViewModelRaceTests {
    private static let ref = "edit-race-leia"
    private static let phone = "+15551234567"
    private static let email = "leia@example.com"

    /// An unchosen SMS on the phone, with an email the channel can move to.
    private static let contact = Contact(
        systemContactRef: ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
        preferredChannel: .sms, preferredChannelValue: phone,
        phoneNumbers: [phone], emailAddresses: [email],
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    private static let card = ContactCard(
        givenName: "Leia", familyName: "Organa",
        phones: [ContactCard.Entry(id: "p1", labelText: "mobile", value: phone)],
        emails: [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
    )

    @Test(
        "A channel pick that lands between the mirror's read and its write keeps its chosen mark",
        arguments: RepositoryContractBackend.allCases
    )
    func pickDuringTheMirrorRefreshSurvives(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let contacts = repositories.contacts
        let id = Self.contact.id
        let email = Self.email
        // The user picks FaceTime on Contact Detail's channel sheet.
        let profile = InterposingProfile(wrapped: repositories.profile) {
            try await contacts.choosePreferredChannel(id: id, channel: .facetime, value: email, chosen: true)
        }
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: FakeContactsWriter(cards: [Self.ref: Self.card]),
            contacts: contacts, profile: profile, runPass: { _ in }
        )
        await viewModel.load()
        // Removing the phone would move the unchosen SMS to the email.
        viewModel.phones[0].value = ""
        viewModel.givenName = "Bail"

        #expect(await viewModel.save())

        let stored = try #require(try await contacts.fetch(id: id))
        #expect(stored.preferredChannel == .facetime)
        #expect(stored.preferredChannelValue == Self.email)
        #expect(stored.preferredChannelIsChosen)
        // The card's other fields still reach the mirror.
        #expect(stored.displayName == "Bail Organa")
        #expect(stored.phoneNumbers.isEmpty)
    }

    /// Records announcements, or passes run.
    @MainActor
    final class Spoken {
        var lines: [String] = []
    }

    @Test("Leaving during a held save lets it finish once, with the mirror refresh and the pass")
    func leavingDuringAHeldSaveFinishesIt() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let fake = FakeContactsWriter(cards: [Self.ref: Self.card])
        let gate = AsyncGate()
        let passes = Spoken()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: HeldSaveWriter(wrapped: fake, gate: gate),
            contacts: repositories.contacts, profile: repositories.profile,
            runPass: { _ in passes.lines.append("pass") }
        )
        await viewModel.load()
        viewModel.leaveDuringSave()
        #expect(!viewModel.leftDuringSave, "Close only counts while a save runs.")
        viewModel.givenName = "Bail"

        let saving = Task { await viewModel.save() }
        await gate.waitUntilArrived()
        #expect(viewModel.isSaving)
        viewModel.leaveDuringSave()
        #expect(viewModel.leftDuringSave)
        #expect(await viewModel.save() == false, "A second save while one runs writes nothing.")

        await gate.open()
        #expect(await saving.value)
        #expect(fake.receivedEdits.count == 1)
        #expect(passes.lines.count == 1)
        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.displayName == "Bail Organa")
    }

    @Test("Close stays up and counts after the card write, while the mirror refresh and the pass run")
    func leavingAfterTheCardWriteIsStillMarked() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let fake = FakeContactsWriter(cards: [Self.ref: Self.card])
        let gate = AsyncGate()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: fake,
            contacts: repositories.contacts, profile: repositories.profile,
            runPass: { _ in await gate.wait() }
        )
        await viewModel.load()
        #expect(!viewModel.replacesBack, "A clean form keeps Back.")
        viewModel.givenName = "Bail"

        let saving = Task { await viewModel.save() }
        await gate.waitUntilArrived()
        // The card came back, so the form is clean, but the save still runs.
        #expect(!viewModel.isDirty)
        #expect(viewModel.isSaving)
        #expect(viewModel.replacesBack, "Back must stay hidden so leaving goes through Close.")
        viewModel.leaveDuringSave()
        #expect(viewModel.leftDuringSave)

        await gate.open()
        #expect(await saving.value)
        #expect(fake.receivedEdits.count == 1)
        #expect(!viewModel.replacesBack, "After the save, Back returns.")
    }

    @Test("A save that fails after the user left is announced without \"still here\"")
    func failureAfterLeavingIsAnnouncedPlainly() async throws {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let fake = FakeContactsWriter(cards: [Self.ref: Self.card])
        let gate = AsyncGate()
        let spoken = Spoken()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: HeldSaveWriter(wrapped: fake, gate: gate),
            contacts: repositories.contacts, profile: repositories.profile,
            runPass: { _ in }, announce: { spoken.lines.append($0) }
        )
        await viewModel.load()
        viewModel.givenName = "Bail"
        fake.failSaves(with: .saveFailed)

        let saving = Task { await viewModel.save() }
        await gate.waitUntilArrived()
        viewModel.leaveDuringSave()
        await gate.open()

        #expect(await saving.value == false)
        #expect(spoken.lines == ["Couldn't save your changes to Contacts."])
    }
}
