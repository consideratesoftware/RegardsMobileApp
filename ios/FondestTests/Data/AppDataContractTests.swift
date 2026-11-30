import Foundation
import Testing
@testable import Fondest

/// Export my data and Delete everything's data seam (TF-15), on both
/// backends. `AppDataGRDBTests` covers what only the database can show.
struct AppDataContractTests {
    static let tableNames: Set<String> = [
        "Contact", "ContactGroup", "DismissedDuplicatePair", "InteractionLog",
        "ReminderWindow", "ScheduledReminder", "UserProfile",
    ]
    static let trialStart = Date(timeIntervalSince1970: 1_790_000_000)

    @Test("Export has every table, each with a row", arguments: RepositoryContractBackend.allCases)
    func exportHasEveryTable(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        try await seedOneRowPerTable(repositories)

        let tables = try await exportedTables(repositories)

        #expect(Set(tables.keys) == Self.tableNames)
        for (name, rows) in tables {
            #expect(!rows.isEmpty, "\(name) exported no row")
        }
    }

    @Test("Erase leaves first-launch state and keeps the trial start", arguments: RepositoryContractBackend.allCases)
    func eraseLeavesFirstLaunchState(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let contact = try await seedOneRowPerTable(repositories)
        let before = try await repositories.profile.fetch()

        try await repositories.data.eraseAll()

        #expect(try await repositories.contacts.fetchAll().isEmpty)
        #expect(try await repositories.groups.fetchAll().isEmpty)
        #expect(try await repositories.groups.dismissedPairKeys().isEmpty)
        let schedule = try await repositories.reminders.fetchSchedule()
        #expect(schedule.contacts.isEmpty && schedule.reminders.isEmpty && schedule.groups.isEmpty)
        #expect(try await repositories.reminders.fetchAllPending().isEmpty)
        #expect(try await repositories.interactions.fetchRecent(forContact: contact.id, limit: 10).isEmpty)
        #expect(try await repositories.window.fetchGlobal() == backend.makeRepositories().window.fetchGlobal())
        let profile = try await repositories.profile.fetch()
        #expect(profile.onboardingCompletedAt == nil)
        #expect(profile.defaultChannel == .sms)
        #expect(profile.trialStartedAt == Self.trialStart)
        #expect(profile.entitlementTier == before.entitlementTier)
        #expect(profile.entitlementRefreshedAt == before.entitlementRefreshedAt)
    }

    @Test("An export after an erase holds only the 2 singleton rows", arguments: RepositoryContractBackend.allCases)
    func exportAfterEraseHasOnlyTheSingletons(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        try await seedOneRowPerTable(repositories)

        try await repositories.data.eraseAll()
        let tables = try await exportedTables(repositories)

        #expect(Set(tables.keys) == Self.tableNames)
        for (name, rows) in tables {
            let expected = name == "ReminderWindow" || name == "UserProfile" ? 1 : 0
            #expect(rows.count == expected, "\(name) has \(rows.count) rows")
        }
    }

    @Test("Erase reaches the tracked and schedule observers", arguments: RepositoryContractBackend.allCases)
    func eraseNotifiesObservers(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        try await seedOneRowPerTable(repositories)
        var tracked = await repositories.contacts.observeTracked().makeAsyncIterator()
        var schedule = await repositories.reminders.observeSchedule().makeAsyncIterator()
        let first = try #require(await schedule.next())
        #expect(!first.contacts.isEmpty)

        try await repositories.data.eraseAll()

        #expect(try #require(await tracked.next()).isEmpty)
        let after = try #require(await schedule.next())
        #expect(after.contacts.isEmpty && after.reminders.isEmpty && after.groups.isEmpty)
    }

    private func exportedTables(_ repositories: RepositoryContractRepositories) async throws -> [String: [Any]] {
        let data = try await repositories.data.exportJSON(exportedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["exportedAt"] as? String == "2027-01-15T08:00:00Z")
        return try #require(object["tables"] as? [String: [Any]])
    }
}

/// One row in every table: a tracked contact in a group, a skipped pair, a
/// logged interaction, a pending reminder, a custom window, and a profile with
/// onboarding done, an email default channel and a trial start
/// (`AppDataContractTests.trialStart`). Returns the contact.
@discardableResult
func seedOneRowPerTable(_ repositories: RepositoryContractRepositories) async throws -> Contact {
    let groupId = try contractUUID(9_501)
    let contact = contractContact(id: try contractUUID(9_502), suffix: "app-data", tracked: true)
    try await repositories.contacts.upsert(contact)
    try await repositories.groups.upsert(ContactGroup(
        id: groupId, displayName: "App data group", primaryContactId: contact.id))
    var grouped = contact
    grouped.contactGroupId = groupId
    try await repositories.contacts.upsert(grouped)
    try await repositories.groups.dismissPair("a|b", at: Date(timeIntervalSince1970: 1_790_000_000))
    try await repositories.interactions.append(InteractionLog(
        contactId: contact.id, occurredAt: Date(timeIntervalSince1970: 1_790_000_000), source: .manual))
    try await repositories.reminders.upsert(ScheduledReminder(
        contactId: contact.id, kind: .cadence, scheduledFor: Date(timeIntervalSince1970: 1_800_100_000),
        osNotificationId: "contact-app-data-cadence"))
    try await repositories.window.saveGlobal(ReminderWindow(
        allowedDays: .allDays,
        allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 8), end: TimeOfDay(hour: 9))],
        timezoneIdentifier: "America/Chicago",
        digestHorizonDays: 30))
    try await repositories.profile.save(UserProfile(
        onboardingCompletedAt: Date(timeIntervalSince1970: 1_790_000_000),
        entitlementTier: .trial,
        entitlementRefreshedAt: Date(timeIntervalSince1970: 1_790_000_100),
        trialStartedAt: AppDataContractTests.trialStart,
        defaultChannel: .email))
    return grouped
}
