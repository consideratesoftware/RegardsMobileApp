import Foundation
import Testing
@testable import Fondest

/// TF-09 (R58): `choosePreferredChannel` and the chosen flag's guard on the
/// default change's compare-and-set, on both backends.
struct PreferredChannelChoiceContractTests {

    private static func seed(
        _ backend: RepositoryContractBackend, id: Int, archivedAt: Date? = nil
    ) async throws -> (RepositoryContractRepositories, Contact) {
        let repositories = try backend.makeRepositories()
        var contact = contractContact(
            id: try contractUUID(id), suffix: "choice-\(id)", tracked: true, archivedAt: archivedAt)
        contact.preferredChannel = .sms
        contact.preferredChannelValue = "+14155550100"
        try await repositories.contacts.upsert(contact)
        let stored = try #require(try await repositories.contacts.fetch(id: contact.id))
        return (repositories, stored)
    }

    @Test("choosePreferredChannel writes only the channel, its value and the flag",
          arguments: RepositoryContractBackend.allCases)
    func choosingAChannelWritesOnlyTheChannelColumns(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 931)
        let bystander = contractContact(id: try contractUUID(932), suffix: "choice-bystander")
        try await repositories.contacts.upsert(bystander)
        let storedBystander = try #require(try await repositories.contacts.fetch(id: bystander.id))

        let matched = try await repositories.contacts.choosePreferredChannel(
            id: stored.id, channel: .whatsapp, value: "+14155550199", chosen: true)

        #expect(matched)
        // `contractContact` seeds every other column, so any of them moving
        // shows up in this whole-value compare.
        var expected = stored
        expected.preferredChannel = .whatsapp
        expected.preferredChannelValue = "+14155550199"
        expected.preferredChannelIsChosen = true
        #expect(try await repositories.contacts.fetch(id: stored.id) == expected)
        #expect(try await repositories.contacts.fetch(id: bystander.id) == storedBystander)
    }

    @Test("Choosing with chosen false clears the flag", arguments: RepositoryContractBackend.allCases)
    func useDefaultClearsTheFlag(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 933)
        _ = try await repositories.contacts.choosePreferredChannel(
            id: stored.id, channel: .signal, value: "+14155550100", chosen: true)

        let matched = try await repositories.contacts.choosePreferredChannel(
            id: stored.id, channel: .sms, value: "+14155550100", chosen: false)

        #expect(matched)
        let reloaded = try #require(try await repositories.contacts.fetch(id: stored.id))
        #expect(reloaded.preferredChannel == .sms)
        #expect(!reloaded.preferredChannelIsChosen)
    }

    @Test("choosePreferredChannel refuses an archived or missing contact and writes nothing",
          arguments: RepositoryContractBackend.allCases)
    func choiceRefusesAnArchivedContact(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(
            backend, id: 934, archivedAt: Date(timeIntervalSince1970: 1_790_000_000))

        let matched = try await repositories.contacts.choosePreferredChannel(
            id: stored.id, channel: .whatsapp, value: "+14155550100", chosen: true)
        let missing = try await repositories.contacts.choosePreferredChannel(
            id: try contractUUID(935), channel: .whatsapp, value: "+14155550100", chosen: true)

        #expect(!matched)
        #expect(!missing)
        #expect(try await repositories.contacts.fetch(id: stored.id) == stored)
    }

    @Test("The default change's compare-and-set skips a chosen channel even when it matches",
          arguments: RepositoryContractBackend.allCases)
    func defaultRewriteSkipsAChosenContact(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 936)
        _ = try await repositories.contacts.choosePreferredChannel(
            id: stored.id, channel: .sms, value: "+14155550100", chosen: true)
        let chosen = try #require(try await repositories.contacts.fetch(id: stored.id))

        let matched = try await repositories.contacts.updatePreferredChannel(
            id: stored.id, expected: .sms, channel: .whatsapp, value: "+14155550100")

        #expect(!matched)
        #expect(try await repositories.contacts.fetch(id: stored.id) == chosen)
    }

    @Test("upsert round trips the chosen flag", arguments: RepositoryContractBackend.allCases)
    func upsertRoundTripsTheFlag(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 937)
        var chosen = stored
        chosen.preferredChannelIsChosen = true

        try await repositories.contacts.upsert(chosen)
        #expect(try await repositories.contacts.fetch(id: stored.id)?.preferredChannelIsChosen == true)

        try await repositories.contacts.upsert(stored)
        #expect(try await repositories.contacts.fetch(id: stored.id)?.preferredChannelIsChosen == false)
    }
}
