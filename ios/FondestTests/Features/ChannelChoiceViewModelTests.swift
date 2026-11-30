import Foundation
import Testing
@testable import Fondest

/// TF-09 (R58): Contact Detail's channel sheet offers only the channels the
/// card can fill, writes the pick with the chosen flag, and runs the pass for
/// that one contact.
@MainActor
struct ChannelChoiceViewModelTests {
    private static let phone = "+14155550100"
    private static let email = "ann@example.com"

    @MainActor
    final class PassLog {
        var ids: [UUID] = []
    }

    private struct PassFailure: Error {}

    private static func person(
        _ name: String, phones: [String], emails: [String], archivedAt: Date? = nil
    ) -> Contact {
        let derived = ChannelCatalog.derivedPreferred(
            phoneNumbers: phones, emailAddresses: emails, defaultChannel: .sms)
        return Contact(
            systemContactRef: "cc-\(name)", displayName: name, tracked: true, cadenceDays: 14,
            preferredChannel: derived.channel, preferredChannelValue: derived.value,
            phoneNumbers: phones, emailAddresses: emails,
            createdAt: Date(timeIntervalSince1970: 1_790_000_000), archivedAt: archivedAt
        )
    }

    private static func repositories(_ contacts: [Contact]) async throws -> RepositoryContractRepositories {
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        for contact in contacts { try await repositories.contacts.upsert(contact) }
        return repositories
    }

    private static func model(
        _ contact: Contact,
        _ repositories: RepositoryContractRepositories,
        log: PassLog = PassLog(),
        passFails: Bool = false
    ) -> ChannelChoiceViewModel {
        ChannelChoiceViewModel(
            contact: contact,
            contacts: repositories.contacts,
            profile: repositories.profile,
            runPass: { id in
                log.ids.append(id)
                if passFails { throw PassFailure() }
            }
        )
    }

    @Test("Options list Use default, the channels the card can fill, then In person")
    func optionsListOnlyChannelsTheCardCanFill() async throws {
        let phoneOnly = Self.person("Ann", phones: [Self.phone], emails: [])
        let emailOnly = Self.person("Bea", phones: [], emails: [Self.email])
        let repositories = try await Self.repositories([phoneOnly, emailOnly])

        #expect(Self.model(phoneOnly, repositories).options == [
            .useDefault, .channel(.sms), .channel(.phoneCall), .channel(.facetime),
            .channel(.whatsapp), .channel(.signal), .channel(.inPerson),
        ])
        #expect(Self.model(emailOnly, repositories).options == [
            .useDefault, .channel(.facetime), .channel(.email), .channel(.inPerson),
        ])
        // A derived channel selects Use default.
        #expect(Self.model(phoneOnly, repositories).selected == .useDefault)
    }

    @Test("A pick stores the channel as chosen and runs the pass for that contact only")
    func choosingRunsThePassForThatContact() async throws {
        let ann = Self.person("Ann", phones: [Self.phone], emails: [])
        let bea = Self.person("Bea", phones: ["+14155550111"], emails: [])
        let repositories = try await Self.repositories([ann, bea])
        let log = PassLog()
        let viewModel = Self.model(ann, repositories, log: log)

        let stored = await viewModel.choose(.channel(.whatsapp))

        #expect(stored == .whatsapp)
        #expect(log.ids == [ann.id])
        let reloaded = try #require(try await repositories.contacts.fetch(id: ann.id))
        #expect(reloaded.preferredChannel == .whatsapp)
        #expect(reloaded.preferredChannelValue == Self.phone)
        #expect(reloaded.preferredChannelIsChosen)
        #expect(try await repositories.contacts.fetch(id: bea.id)?.preferredChannelIsChosen == false)
        #expect(ChannelChoiceViewModel.announcement(for: stored) == "Preferred channel set to WhatsApp.")
        // Reopening the sheet selects the chosen channel.
        #expect(Self.model(reloaded, repositories).selected == .channel(.whatsapp))
    }

    @Test("Use default takes the stored default's derivation and clears the flag")
    func useDefaultUsesTheStoredDefault() async throws {
        let ann = Self.person("Ann", phones: [Self.phone], emails: [Self.email])
        let repositories = try await Self.repositories([ann])
        var profile = try await repositories.profile.fetch()
        profile.defaultChannel = .email
        try await repositories.profile.save(profile)
        _ = try await repositories.contacts.choosePreferredChannel(
            id: ann.id, channel: .inPerson, value: "", chosen: true)
        let viewModel = Self.model(ann, repositories)
        await viewModel.load()
        #expect(viewModel.label(for: .useDefault) == "Use default (Email)")

        let stored = await viewModel.choose(.useDefault)

        #expect(stored == .email)
        let reloaded = try #require(try await repositories.contacts.fetch(id: ann.id))
        #expect(reloaded.preferredChannel == .email)
        #expect(reloaded.preferredChannelValue == Self.email)
        #expect(!reloaded.preferredChannelIsChosen)
    }

    @Test("A refused write keeps the old channel, runs no pass and reports failure")
    func failedWriteKeepsTheOldChannel() async throws {
        let archived = Self.person(
            "Ann", phones: [Self.phone], emails: [], archivedAt: Date(timeIntervalSince1970: 1_790_100_000))
        let repositories = try await Self.repositories([archived])
        let before = try #require(try await repositories.contacts.fetch(id: archived.id))
        let log = PassLog()

        let stored = await Self.model(archived, repositories, log: log).choose(.channel(.signal))

        #expect(stored == nil)
        #expect(log.ids.isEmpty)
        #expect(try await repositories.contacts.fetch(id: archived.id) == before)
        #expect(ChannelChoiceViewModel.announcement(for: stored) == "Couldn't change the channel.")
    }

    @Test("A pass failure after the write still reports the stored channel")
    func passFailureAfterAChoiceStillReportsSaved() async throws {
        let ann = Self.person("Ann", phones: [Self.phone], emails: [])
        let repositories = try await Self.repositories([ann])
        let log = PassLog()

        let stored = await Self.model(ann, repositories, log: log, passFails: true).choose(.channel(.inPerson))

        #expect(stored == .inPerson)
        #expect(log.ids == [ann.id])
        let reloaded = try #require(try await repositories.contacts.fetch(id: ann.id))
        #expect(reloaded.preferredChannel == .inPerson)
        #expect(reloaded.preferredChannelValue.isEmpty)
        #expect(reloaded.preferredChannelIsChosen)
    }
}
