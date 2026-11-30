import Foundation
import GRDB
import Testing
@testable import Regards

/// TF-08 slice 3 (R58): `UserProfile.defaultChannel` round trip and the
/// `updatePreferredChannel` compare-and-set, on both backends.
struct DefaultChannelContractTests {

    @Test("defaultChannel round trips through the profile repository", arguments: RepositoryContractBackend.allCases)
    func defaultChannelRoundTrips(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        #expect(try await repositories.profile.fetch().defaultChannel == .sms)

        var profile = try await repositories.profile.fetch()
        profile.defaultChannel = .whatsapp
        try await repositories.profile.save(profile)

        #expect(try await repositories.profile.fetch().defaultChannel == .whatsapp)
    }

    @Test("An unknown or non-choice stored default channel decodes to sms")
    func unknownStoredChannelDecodesToSms() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()
        for raw in ["carrier_pigeon", "", "telegram"] {
            try await queue.write { db in
                try db.execute(sql: "UPDATE UserProfile SET defaultChannel = ?", arguments: [raw])
            }
            #expect(try await GRDBRepositories(dbQueue: queue).profile.fetch().defaultChannel == .sms)
        }
    }

    // MARK: - updatePreferredChannel

    private static func seed(
        _ backend: RepositoryContractBackend, id: Int
    ) async throws -> (RepositoryContractRepositories, Contact) {
        let repositories = try backend.makeRepositories()
        var contact = contractContact(id: try contractUUID(id), suffix: "channel-\(id)", tracked: true)
        contact.preferredChannel = .sms
        contact.preferredChannelValue = "+14155550100"
        try await repositories.contacts.upsert(contact)
        let stored = try #require(try await repositories.contacts.fetch(id: contact.id))
        return (repositories, stored)
    }

    @Test("updatePreferredChannel writes the pair when the expected channel matches",
          arguments: RepositoryContractBackend.allCases)
    func writesWhenExpectedMatches(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 901)

        let matched = try await repositories.contacts.updatePreferredChannel(
            id: stored.id, expected: .sms, channel: .email, value: "channel-901@example.com")

        #expect(matched)
        let reloaded = try #require(try await repositories.contacts.fetch(id: stored.id))
        #expect(reloaded.preferredChannel == .email)
        #expect(reloaded.preferredChannelValue == "channel-901@example.com")
    }

    @Test("updatePreferredChannel refuses and writes nothing when the channel differs",
          arguments: RepositoryContractBackend.allCases)
    func refusesWhenTheChannelDiffers(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 902)

        let matched = try await repositories.contacts.updatePreferredChannel(
            id: stored.id, expected: .whatsapp, channel: .email, value: "x@example.com")

        #expect(!matched)
        #expect(try await repositories.contacts.fetch(id: stored.id) == stored)
    }

    @Test("updatePreferredChannel returns false for a missing id", arguments: RepositoryContractBackend.allCases)
    func returnsFalseForAMissingId(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let matched = try await repositories.contacts.updatePreferredChannel(
            id: try contractUUID(903), expected: .sms, channel: .email, value: "x@example.com")
        #expect(!matched)
    }

    @Test("updatePreferredChannel leaves every other field alone", arguments: RepositoryContractBackend.allCases)
    func leavesOtherFieldsAlone(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 904)
        let bystander = contractContact(id: try contractUUID(905), suffix: "channel-bystander")
        try await repositories.contacts.upsert(bystander)
        let storedBystander = try #require(try await repositories.contacts.fetch(id: bystander.id))

        _ = try await repositories.contacts.updatePreferredChannel(
            id: stored.id, expected: .sms, channel: .signal, value: "+14155550199")

        var expected = stored
        expected.preferredChannel = .signal
        expected.preferredChannelValue = "+14155550199"
        #expect(try await repositories.contacts.fetch(id: stored.id) == expected)
        #expect(try await repositories.contacts.fetch(id: bystander.id) == storedBystander)
    }

    @Test("observeTracked emits after a channel write", arguments: RepositoryContractBackend.allCases)
    func observeTrackedEmitsAfterAChannelWrite(backend: RepositoryContractBackend) async throws {
        let (repositories, stored) = try await Self.seed(backend, id: 906)
        let stream = await repositories.contacts.observeTracked()
        var iterator = stream.makeAsyncIterator()

        _ = try await repositories.contacts.updatePreferredChannel(
            id: stored.id, expected: .sms, channel: .signal, value: "+14155550199")

        let emitted = try #require(await iterator.next())
        #expect(emitted.first { $0.id == stored.id }?.preferredChannel == .signal)
    }
}
