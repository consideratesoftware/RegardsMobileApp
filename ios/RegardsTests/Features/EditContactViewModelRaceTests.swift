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
}
