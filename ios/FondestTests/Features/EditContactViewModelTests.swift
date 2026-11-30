import Foundation
import Testing
@testable import Fondest

/// TF-09 (R13, R17, R51): the Edit Contact form loads the system card, sends
/// Contacts only the fields the user changed, keeps the typed rows when a
/// save fails, refreshes the local mirror from the card the store kept, and
/// runs the pass for that one contact.
@MainActor
struct EditContactViewModelTests {
    private static let ref = "edit-leia"
    private static let phone = "+15551234567"
    private static let email = "leia@example.com"

    @MainActor
    final class PassLog {
        var ids: [UUID] = []
    }

    private struct PassFailure: Error {}

    private static let card = ContactCard(
        givenName: "Leia", familyName: "Organa",
        phones: [
            ContactCard.Entry(id: "p1", label: "_$!<Mobile>!$_", labelText: "mobile", value: phone),
            ContactCard.Entry(id: "p2", label: "_$!<Home>!$_", labelText: "home", value: "+15557654321"),
        ],
        emails: [ContactCard.Entry(id: "e1", labelText: "home", value: email)]
    )

    private static let contact = Contact(
        systemContactRef: ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
        preferredChannel: .sms, preferredChannelValue: phone,
        phoneNumbers: [phone, "+15557654321"], emailAddresses: [email],
        notes: "Likes tea.",
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    private static func repositories() async throws -> RepositoryContractRepositories {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(contact)
        return repositories
    }

    private static func model(
        writer: FakeContactsWriter,
        contacts: any ContactRepository,
        profile: any UserProfileRepository,
        contact: Contact = EditContactViewModelTests.contact,
        log: PassLog = PassLog(),
        passFails: Bool = false
    ) -> EditContactViewModel {
        EditContactViewModel(
            contact: contact,
            writer: writer,
            contacts: contacts,
            profile: profile,
            runPass: { id in
                log.ids.append(id)
                if passFails { throw PassFailure() }
            }
        )
    }

    private static func loaded(
        _ writer: FakeContactsWriter = FakeContactsWriter(cards: [ref: card]),
        log: PassLog = PassLog(),
        passFails: Bool = false
    ) async throws -> (EditContactViewModel, FakeContactsWriter, RepositoryContractRepositories) {
        let repositories = try await repositories()
        let viewModel = model(
            writer: writer, contacts: repositories.contacts, profile: repositories.profile,
            log: log, passFails: passFails
        )
        await viewModel.load()
        return (viewModel, writer, repositories)
    }

    // MARK: - Load

    @Test("Load shows the system card and the local notes")
    func loadShowsTheSystemCard() async throws {
        let (viewModel, _, _) = try await Self.loaded()
        #expect(viewModel.state == .form)
        #expect(viewModel.givenName == "Leia")
        #expect(viewModel.familyName == "Organa")
        #expect(viewModel.phones.map(\.value) == [Self.phone, "+15557654321"])
        #expect(viewModel.emails.map(\.value) == [Self.email])
        #expect(viewModel.notes == "Likes tea.")
        #expect(!viewModel.isDirty)

        // A second load (the screen reappearing) keeps what the user typed.
        viewModel.givenName = "Ben"
        await viewModel.load()
        #expect(viewModel.givenName == "Ben")
    }

    @Test("Denied access shows the access-off state with Open Settings")
    func deniedShowsAccessOff() async throws {
        let writer = FakeContactsWriter(status: .denied, cards: [Self.ref: Self.card])
        let (viewModel, _, _) = try await Self.loaded(writer)
        #expect(viewModel.state == .accessOff(.denied))
        #expect(EditContactViewModel.accessAction(for: .denied) == .openSettings)
        #expect(!viewModel.isDirty)
        #expect(writer.receivedEdits.isEmpty)
    }

    @Test("Not determined offers Allow Contacts access, which asks and then loads")
    func notDeterminedOffersAllowAccess() async throws {
        let writer = FakeContactsWriter(status: .notDetermined, cards: [Self.ref: Self.card])
        let (viewModel, _, _) = try await Self.loaded(writer)
        #expect(viewModel.state == .accessOff(.notDetermined))
        #expect(EditContactViewModel.accessAction(for: .notDetermined) == .allowAccess)

        writer.grantOnRequest(.authorized)
        await viewModel.allowAccess()
        #expect(viewModel.state == .form)
        #expect(viewModel.givenName == "Leia")
    }

    @Test("Restricted access shows the copy with no button")
    func restrictedHasNoAction() async throws {
        let writer = FakeContactsWriter(status: .restricted, cards: [Self.ref: Self.card])
        let (viewModel, _, _) = try await Self.loaded(writer)
        #expect(viewModel.state == .accessOff(.restricted))
        #expect(EditContactViewModel.accessAction(for: .restricted) == nil)
    }

    @Test("A card the store can't find shows not found; Limited offers Open Settings")
    func missingCardShowsNotFound() async throws {
        let (authorized, _, _) = try await Self.loaded(FakeContactsWriter(cards: [:]))
        #expect(authorized.state == .contactNotFound)
        #expect(authorized.accessStatus == .authorized)

        let (limited, _, _) = try await Self.loaded(FakeContactsWriter(status: .limited, cards: [:]))
        #expect(limited.state == .contactNotFound)
        #expect(limited.accessStatus == .limited)
        #expect(EditContactViewModel.accessAction(for: .limited) == .openSettings)
    }

    // MARK: - Save

    @Test("Saving sends only the edited field")
    func savingSendsOnlyTheEditedField() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.phones[0].value = "+15550001111"
        #expect(viewModel.isDirty)

        #expect(await viewModel.save())

        let sent = try #require(writer.receivedEdits.first)
        #expect(writer.receivedEdits.count == 1)
        #expect(sent.identifier == Self.ref)
        #expect(sent.edit == ContactCardEdit(phones: [.change(id: "p1", value: "+15550001111")]))
        #expect(viewModel.state == .form)
        #expect(!viewModel.isDirty)
    }

    @Test("A clean form is not dirty, and Save writes nothing")
    func cleanFormIsNotDirtyAndSaveDoesNothing() async throws {
        let log = PassLog()
        let (viewModel, writer, _) = try await Self.loaded(log: log)
        #expect(!viewModel.isDirty)
        #expect(viewModel.edit.isEmpty)

        // Typing and then restoring the value is still clean.
        viewModel.givenName = "Le"
        viewModel.givenName = "Leia"
        #expect(!viewModel.isDirty)

        #expect(await viewModel.save() == false)
        #expect(writer.receivedEdits.isEmpty)
        #expect(log.ids.isEmpty)
    }

    @Test("A failed save keeps the typed values and the form dirty")
    func failedSaveKeepsTypedValues() async throws {
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        writer.failSaves(with: .saveFailed)
        let log = PassLog()
        let (viewModel, _, repositories) = try await Self.loaded(writer, log: log)
        viewModel.givenName = "Ben"
        viewModel.addPhone()
        viewModel.phones[2].value = "+15550002222"

        #expect(await viewModel.save() == false)

        #expect(viewModel.state == .saveFailed(.saveFailed))
        #expect(viewModel.givenName == "Ben")
        #expect(viewModel.phones.map(\.value) == [Self.phone, "+15557654321", "+15550002222"])
        #expect(viewModel.isDirty)
        #expect(log.ids.isEmpty)
        #expect(try await repositories.contacts.fetch(id: Self.contact.id)?.displayName == "Leia Organa")

        // Save is still there: a retry that works writes the same edit.
        writer.failSaves(with: nil)
        #expect(await viewModel.save())
        #expect(writer.receivedEdits.count == 2)
        #expect(writer.receivedEdits[0].edit == writer.receivedEdits[1].edit)
    }

    @Test("Access lost between load and save keeps the typed values")
    func accessLostAtSaveKeepsTypedValues() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.familyName = "Solo"
        writer.setStatus(.denied)

        #expect(await viewModel.save() == false)

        #expect(viewModel.state == .saveFailed(.accessOff(.denied)))
        #expect(viewModel.familyName == "Solo")
        #expect(viewModel.isDirty)
    }

    @Test("Clearing both names on a named card is refused without a write")
    func blankNameIsRejectedWithoutAWrite() async throws {
        let (viewModel, writer, _) = try await Self.loaded()
        viewModel.givenName = "  "
        viewModel.familyName = ""

        #expect(await viewModel.save() == false)

        #expect(writer.receivedEdits.isEmpty)
        #expect(viewModel.nameMessage == "Add a first or last name.")
        #expect(viewModel.state == .form)

        // A card with no name (a company card) stays saveable.
        let unnamed = ContactCard(givenName: "", familyName: "", phones: [])
        #expect(!EditContactViewModel.clearsTheName(base: unnamed, givenName: "", familyName: ""))
    }

    @Test("A save refreshes the local mirror from the card the store kept")
    func saveUpdatesTheLocalMirrorFromTheRefetch() async throws {
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        let (viewModel, _, repositories) = try await Self.loaded(writer)
        viewModel.givenName = "Ben"
        viewModel.phones[0].value = "555 000 1111"
        // The store kept a reformatted number.
        var kept = Self.card
        kept.givenName = "Ben"
        kept.phones[0].value = "+15550001111"
        writer.returnOnSave(kept)

        #expect(await viewModel.save())

        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.displayName == "Ben Organa")
        #expect(stored.phoneNumbers == ["+15550001111", "+15557654321"])
        // The old value is gone, so the channel value follows the new first phone.
        #expect(stored.preferredChannelValue == "+15550001111")
        #expect(stored.preferredChannel == .sms)
        #expect(stored.notes == "Likes tea.")
        // The form shows what the store kept.
        #expect(viewModel.phones[0].value == "+15550001111")
        #expect(!viewModel.isDirty)
    }

    @Test("A save runs the pass for that contact, and the reminder names the new name")
    func saveRunsThePassForThatContact() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let stored = try await fixture.addContact(1)
        let requestId = PassFixture.requestId(stored)
        try await fixture.pass.runFull()
        #expect(try await fixture.pendingRequest(requestId)?.body.contains("Pass 1") == true)

        let writer = FakeContactsWriter(cards: [
            stored.systemContactRef: ContactCard(givenName: "Pass", familyName: "1"),
        ])
        let viewModel = EditContactViewModel(
            contact: stored, writer: writer, contacts: fixture.repositories.contacts,
            profile: fixture.repositories.profile,
            runPass: { try await fixture.pass.run(for: $0) }
        )
        await viewModel.load()
        viewModel.givenName = "Padme"

        #expect(await viewModel.save())

        let request = try #require(try await fixture.pendingRequest(requestId))
        // The first name, from the given name the save wrote (TF-12).
        #expect(request.body == "Time to catch up with Padme.")
    }

    @Test("A pass failure after the Contacts write still reports saved")
    func passFailureAfterSaveStillReportsSaved() async throws {
        let log = PassLog()
        let (viewModel, _, repositories) = try await Self.loaded(log: log, passFails: true)
        viewModel.givenName = "Ben"

        #expect(await viewModel.save())

        #expect(log.ids == [Self.contact.id])
        #expect(viewModel.state == .form)
        #expect(try await repositories.contacts.fetch(id: Self.contact.id)?.displayName == "Ben Organa")
    }

    @Test("Two Save taps at once write once")
    func doubleSaveWritesOnce() async throws {
        let log = PassLog()
        let (viewModel, writer, _) = try await Self.loaded(log: log)
        viewModel.givenName = "Ben"

        async let first = viewModel.save()
        async let second = viewModel.save()
        let results = await [first, second]

        #expect(results.filter { $0 }.count == 1)
        #expect(writer.receivedEdits.count == 1)
        #expect(log.ids == [Self.contact.id])
    }
}
