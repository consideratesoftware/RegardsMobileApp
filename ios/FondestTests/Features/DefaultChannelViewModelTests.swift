import Foundation
import GRDB
import Testing
@testable import Regards

/// TF-08 slice 4 (R58): the Settings default channel row rewrites only the
/// contacts whose channel came from their contact card, writes the channel and
/// its value together, saves the profile last, then runs the pass.
@MainActor
struct DefaultChannelViewModelTests {
    private static let phone = "+14155550100"
    private static let email = "ann@example.com"

    private static func person(
        _ name: String, channel: Channel, value: String, phones: [String], emails: [String]
    ) -> Contact {
        Contact(
            systemContactRef: "dc-\(name)", displayName: name,
            preferredChannel: channel, preferredChannelValue: value,
            phoneNumbers: phones, emailAddresses: emails,
            createdAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
    }

    private struct World {
        let environment: AppEnvironment
        let passes: PassCounter
    }

    @MainActor
    final class PassCounter {
        var runs = 0
    }

    private static func world(_ contacts: [Contact], defaultChannel: Channel = .sms) async throws -> World {
        let environment = ProductionRepositoryFactory.makeEnvironment(
            database: try DatabaseFactory.makeInMemoryDatabase()
        )
        for contact in contacts { try await environment.contacts.upsert(contact) }
        var profile = try await environment.profile.fetch()
        profile.defaultChannel = defaultChannel
        try await environment.profile.save(profile)
        return World(environment: environment, passes: PassCounter())
    }

    private static func model(
        _ world: World,
        contacts: (any ContactRepository)? = nil,
        profile: (any UserProfileRepository)? = nil,
        waitForReconciliation: @escaping @MainActor () async -> Bool = { false }
    ) -> DefaultChannelViewModel {
        let passes = world.passes
        return DefaultChannelViewModel(
            profile: profile ?? world.environment.profile,
            contacts: contacts ?? world.environment.contacts,
            reschedule: { passes.runs += 1 },
            waitForReconciliation: waitForReconciliation
        )
    }

    @Test("Load shows the stored default")
    func loadShowsTheStoredDefault() async throws {
        let world = try await Self.world([], defaultChannel: .signal)
        let viewModel = Self.model(world)
        #expect(viewModel.selection == nil)

        await viewModel.load()

        #expect(viewModel.selection == .signal)
    }

    @Test("Choosing rewrites only contacts whose channel came from the card, and runs the pass once")
    func choosingRederivesOnlyDerivedContacts() async throws {
        let derived = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [Self.email])
        let emailOnly = Self.person("Bea", channel: .email, value: Self.email, phones: [], emails: [Self.email])
        let custom = Self.person("Cam", channel: .whatsapp, value: Self.phone, phones: [Self.phone], emails: [])
        let world = try await Self.world([derived, emailOnly, custom])
        let viewModel = Self.model(world)
        await viewModel.load()

        #expect(await viewModel.choose(.signal))

        let contacts = world.environment.contacts
        #expect(try await contacts.fetch(id: derived.id)?.preferredChannel == .signal)
        #expect(try await contacts.fetch(id: emailOnly.id)?.preferredChannel == .email)
        #expect(try await contacts.fetch(id: custom.id)?.preferredChannel == .whatsapp)
        #expect(try await world.environment.profile.fetch().defaultChannel == .signal)
        #expect(viewModel.selection == .signal)
        #expect(world.passes.runs == 1)
    }

    @Test("An archived contact on the old derived channel is rewritten too")
    func archivedContactIsRewritten() async throws {
        var archived = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        archived.archivedAt = Date(timeIntervalSince1970: 1_790_100_000)
        let world = try await Self.world([archived])
        let viewModel = Self.model(world)
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp))

        let stored = try #require(try await world.environment.contacts.fetch(id: archived.id))
        #expect(stored.preferredChannel == .whatsapp)
    }

    @Test("A contact added by a pass still running at save time is rewritten after the pass ends")
    func contactAddedDuringPassIsRewritten() async throws {
        let world = try await Self.world([])
        let late = Self.person("Late", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let contacts = world.environment.contacts
        var waits = 0
        let viewModel = Self.model(world, waitForReconciliation: {
            waits += 1
            // The second wait is the one after the profile save. The pass
            // finishes its insert with the old default while we wait.
            guard waits == 2 else { return false }
            try? await contacts.upsert(late)
            return true
        })
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp))

        let stored = try #require(try await contacts.fetch(id: late.id))
        #expect(stored.preferredChannel == .whatsapp)
    }

    @Test("A contact added between the rewrite and the save is rewritten after the save")
    func contactAddedBeforeSaveIsRewritten() async throws {
        let world = try await Self.world([])
        let late = Self.person("Late", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let racing = UpsertBeforeSaveProfileRepository(
            world.environment.profile, contacts: world.environment.contacts, contact: late
        )
        let viewModel = Self.model(world, profile: racing)
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp))

        let stored = try #require(try await world.environment.contacts.fetch(id: late.id))
        #expect(stored.preferredChannel == .whatsapp)
    }

    @Test("Text to Email writes the email value, and the link builds", arguments: [true, false])
    func switchingBetweenPhoneAndEmailMovesTheValue(textToEmail: Bool) async throws {
        let start: Channel = textToEmail ? .sms : .email
        let target: Channel = textToEmail ? .email : .sms
        let startValue = textToEmail ? Self.phone : Self.email
        let ann = Self.person("Ann", channel: start, value: startValue, phones: [Self.phone], emails: [Self.email])
        let world = try await Self.world([ann], defaultChannel: start)
        let viewModel = Self.model(world)
        await viewModel.load()

        #expect(await viewModel.choose(target))

        let stored = try #require(try await world.environment.contacts.fetch(id: ann.id))
        #expect(stored.preferredChannel == target)
        #expect(stored.preferredChannelValue == (textToEmail ? Self.email : Self.phone))
        #expect(DeepLinkBuilder.build(channel: stored.preferredChannel, value: stored.preferredChannelValue) != nil)
    }

    @Test("Choosing the stored default writes nothing and runs no pass")
    func choosingTheSameValueWritesNothing() async throws {
        let ann = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let world = try await Self.world([ann])
        let tracking = ScriptedPreferredChannelRepository(world.environment.contacts)
        let viewModel = Self.model(world, contacts: tracking)
        await viewModel.load()

        #expect(await viewModel.choose(.sms))

        #expect(await tracking.writeCalls == 0)
        #expect(world.passes.runs == 0)
        #expect(viewModel.errorMessage == nil)
    }

    @Test("A failed contact write keeps the old default, shows the error, and a retry finishes")
    func contactWriteFailureLeavesTheProfileAndRetryFinishes() async throws {
        let ann = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let bea = Self.person("Bea", channel: .sms, value: "+14155550101", phones: ["+14155550101"], emails: [])
        let world = try await Self.world([ann, bea])
        let flaky = ScriptedPreferredChannelRepository(world.environment.contacts, failOnWrite: 2)
        let viewModel = Self.model(world, contacts: flaky)
        await viewModel.load()

        #expect(await viewModel.choose(.signal) == false)

        #expect(viewModel.errorMessage == DefaultChannelViewModel.errorText)
        #expect(viewModel.selection == .sms)
        #expect(try await world.environment.profile.fetch().defaultChannel == .sms)
        #expect(world.passes.runs == 0)

        #expect(await viewModel.choose(.signal))

        let channels = try await world.environment.contacts.fetchAll().map(\.preferredChannel)
        #expect(channels == [.signal, .signal])
        #expect(try await world.environment.profile.fetch().defaultChannel == .signal)
        #expect(viewModel.errorMessage == nil)
        #expect(world.passes.runs == 1)
    }

    @Test("A corrupt contact row is skipped, the good rows are rewritten, and the choice saves")
    func corruptRowDoesNotBlockTheChange() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()
        let environment = ProductionRepositoryFactory.makeEnvironment(database: queue)
        let ann = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let bad = Self.person("Bad", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        try await environment.contacts.upsert(ann)
        try await environment.contacts.upsert(bad)
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE Contact SET phonesJson = 'not json' WHERE id = ?",
                arguments: [bad.id.uuidString])
        }
        let passes = PassCounter()
        let viewModel = DefaultChannelViewModel(
            profile: environment.profile, contacts: environment.contacts,
            reschedule: { passes.runs += 1 }, waitForReconciliation: { false })
        await viewModel.load()

        #expect(await viewModel.choose(.signal))

        #expect(try await environment.contacts.fetch(id: ann.id)?.preferredChannel == .signal)
        #expect(try await environment.profile.fetch().defaultChannel == .signal)
        #expect(viewModel.errorMessage == nil)
        #expect(passes.runs == 1)
        let stillThere = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM Contact WHERE id = ?", arguments: [bad.id.uuidString])
        }
        #expect(stillThere == 1)
    }

    @Test("A failed profile save shows the error and keeps the picker on the stored default")
    func profileSaveFailureShowsTheError() async throws {
        let world = try await Self.world([])
        let failing = FailingSaveProfileRepository(world.environment.profile)
        let viewModel = Self.model(world, profile: failing)
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp) == false)

        #expect(viewModel.errorMessage == DefaultChannelViewModel.errorText)
        #expect(viewModel.selection == .sms)
        #expect(try await world.environment.profile.fetch().defaultChannel == .sms)
        #expect(world.passes.runs == 0)
    }

    /// TF-09 (R58): a contact whose channel the user chose keeps it through a
    /// default change, even when it equals what the old default derives.
    @Test("A chosen channel survives a default change while a derived one moves")
    func chosenChannelSurvivesADefaultChange() async throws {
        let chosen = Self.person("Ann", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let derived = Self.person("Bea", channel: .sms, value: Self.phone, phones: [Self.phone], emails: [])
        let world = try await Self.world([chosen, derived])
        #expect(try await world.environment.contacts.choosePreferredChannel(
            id: chosen.id, channel: .sms, value: Self.phone, chosen: true))
        let viewModel = Self.model(world)
        await viewModel.load()

        #expect(await viewModel.choose(.whatsapp))

        let keptChoice = try #require(try await world.environment.contacts.fetch(id: chosen.id))
        #expect(keptChoice.preferredChannel == .sms)
        #expect(keptChoice.preferredChannelIsChosen)
        let moved = try #require(try await world.environment.contacts.fetch(id: derived.id))
        #expect(moved.preferredChannel == .whatsapp)
        #expect(!moved.preferredChannelIsChosen)
    }
}

/// Passes everything through, counts `updatePreferredChannel` calls, and can
/// make one numbered call throw.
private actor ScriptedPreferredChannelRepository: ContactRepository {
    private let wrapped: any ContactRepository
    private let failOnWrite: Int?
    private(set) var writeCalls = 0

    init(_ wrapped: any ContactRepository, failOnWrite: Int? = nil) {
        self.wrapped = wrapped
        self.failOnWrite = failOnWrite
    }

    func fetchAll() async throws -> [Contact] { try await wrapped.fetchAll() }
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport {
        try await wrapped.fetchAllWithDiagnostics()
    }
    func fetchTracked() async throws -> [Contact] { try await wrapped.fetchTracked() }
    func fetch(id: UUID) async throws -> Contact? { try await wrapped.fetch(id: id) }
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        try await wrapped.fetchMembers(ofGroup: groupId)
    }
    func upsert(_ contact: Contact) async throws { try await wrapped.upsert(contact) }
    func archive(id: UUID, at: Date) async throws { try await wrapped.archive(id: id, at: at) }

    @discardableResult
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool {
        writeCalls += 1
        if writeCalls == failOnWrite { throw RepositoryFakeFailure() }
        return try await wrapped.updatePreferredChannel(id: id, expected: expected, channel: channel, value: value)
    }
}

private struct FailingSaveProfileRepository: UserProfileRepository {
    let wrapped: any UserProfileRepository
    init(_ wrapped: any UserProfileRepository) { self.wrapped = wrapped }
    func fetch() async throws -> UserProfile { try await wrapped.fetch() }
    func save(_ profile: UserProfile) async throws { throw RepositoryFakeFailure() }
}

/// Adds a contact (under the old default) just before the profile save, as a
/// reconcile pass that finishes between the rewrite and the save would.
private struct UpsertBeforeSaveProfileRepository: UserProfileRepository {
    let wrapped: any UserProfileRepository
    let contacts: any ContactRepository
    let contact: Contact
    init(_ wrapped: any UserProfileRepository, contacts: any ContactRepository, contact: Contact) {
        self.wrapped = wrapped
        self.contacts = contacts
        self.contact = contact
    }
    func fetch() async throws -> UserProfile { try await wrapped.fetch() }
    func save(_ profile: UserProfile) async throws {
        try await contacts.upsert(contact)
        try await wrapped.save(profile)
    }
}
