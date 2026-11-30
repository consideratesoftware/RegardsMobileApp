import Foundation
import GRDB
import Testing
@testable import Regards

/// Schema v5 (`UserProfile.defaultChannel`, ARCHITECTURE.md §7; R58): fresh
/// creation and upgrades from v4 and v1. v5 also moves every stored
/// `phone_call` contact to `sms`, because no build let a user pick a channel,
/// so each one came from the importer's old rule.
struct DatabaseMigratorV5Tests {

    @Test("Fresh latest schema has a TEXT NOT NULL defaultChannel defaulting to sms, and the profile reads .sms")
    func freshCreateHasDefaultChannelSms() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()

        let column = try await queue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info('UserProfile')")
                .first { ($0["name"] as String) == "defaultChannel" }
                .map { row in
                    (type: row["type"] as String,
                     notNull: row["notnull"] as Int,
                     defaultValue: row["dflt_value"] as String?)
                }
        }
        let found = try #require(column, "UserProfile has no defaultChannel column")
        #expect(found.type == "TEXT")
        #expect(found.notNull == 1)
        #expect(found.defaultValue == "'sms'")
        #expect(try await GRDBRepositories(dbQueue: queue).profile.fetch().defaultChannel == .sms)
    }

    @Test("v4 upgrade keeps the profile row and sets the default channel to sms")
    func upgradeFromV4KeepsTheProfileAndSetsSms() async throws {
        let queue = try DatabaseQueue()
        let migrator = RegardsSchema.migrator()
        try migrator.migrate(queue, upTo: "v4")
        try await queue.write { db in
            try db.execute(sql: """
                UPDATE UserProfile
                SET onboardingCompletedAt = 1700000000, entitlementTier = 'lifetime',
                    entitlementRefreshedAt = 1700000100, trialStartedAt = 1690000000
                """)
        }

        try migrator.migrate(queue)

        let profile = try await GRDBRepositories(dbQueue: queue).profile.fetch()
        #expect(profile.defaultChannel == .sms)
        #expect(profile.entitlementTier == .lifetime)
        #expect(profile.onboardingCompletedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(profile.entitlementRefreshedAt == Date(timeIntervalSince1970: 1_700_000_100))
        #expect(profile.trialStartedAt == Date(timeIntervalSince1970: 1_690_000_000))
    }

    @Test("v4 upgrade moves phone_call contacts to sms and leaves every other channel and value alone")
    func upgradeFromV4MovesPhoneCallContactsToSms() async throws {
        let queue = try DatabaseQueue()
        let migrator = RegardsSchema.migrator()
        try migrator.migrate(queue, upTo: "v4")
        let seeds: [(id: String, channel: String, value: String)] = [
            ("c1", "phone_call", "+15555550101"),
            ("c2", "email", "a@example.com"),
            ("c3", "whatsapp", "+15555550103"),
            ("c4", "phone_call", ""),
            ("c5", "not_a_channel", "raw"),
        ]
        try await queue.write { db in
            for seed in seeds {
                try db.execute(
                    sql: """
                        INSERT INTO Contact
                            (id, systemContactRef, displayName, preferredChannel, preferredChannelValue, createdAt)
                        VALUES (?, ?, 'Seed', ?, ?, 1700000000)
                        """,
                    arguments: [seed.id, "ref-\(seed.id)", seed.channel, seed.value])
            }
        }

        try migrator.migrate(queue)

        let stored = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, preferredChannel, preferredChannelValue FROM Contact ORDER BY id")
                .map { ($0["id"] as String, $0["preferredChannel"] as String, $0["preferredChannelValue"] as String) }
        }
        #expect(stored.map(\.0) == ["c1", "c2", "c3", "c4", "c5"])
        #expect(stored.map(\.1) == ["sms", "email", "whatsapp", "sms", "not_a_channel"])
        #expect(stored.map(\.2) == ["+15555550101", "a@example.com", "+15555550103", "", "raw"])
    }

    @Test("v1 upgrade reaches v5 with the new column and the backfill")
    func upgradeFromV1ReachesV5() async throws {
        let queue = try DatabaseQueue()
        let migrator = RegardsSchema.migrator()
        try migrator.migrate(queue, upTo: "v1")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO Contact (id, systemContactRef, displayName, preferredChannel, createdAt)
                VALUES ('00000000-0000-0000-0000-000000000001', 'ref-1', 'Seed', 'phone_call', 1700000000)
                """)
        }

        try migrator.migrate(queue)

        let repositories = GRDBRepositories(dbQueue: queue)
        #expect(try await repositories.profile.fetch().defaultChannel == .sms)
        let contact = try #require(try await repositories.contacts.fetchAll().first)
        #expect(contact.preferredChannel == .sms)
    }

    @Test("A second launch's migrate keeps a chosen default channel and does not rerun the backfill")
    func secondMigrateKeepsTheChosenDefault() async throws {
        let queue = try DatabaseQueue()
        try RegardsSchema.migrator().migrate(queue)
        let repositories = GRDBRepositories(dbQueue: queue)
        var profile = try await repositories.profile.fetch()
        profile.defaultChannel = .signal
        try await repositories.profile.save(profile)
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO Contact (id, systemContactRef, displayName, preferredChannel, createdAt)
                VALUES ('00000000-0000-0000-0000-000000000001', 'ref-1', 'Seed', 'phone_call', 1700000000)
                """)
        }

        try RegardsSchema.migrator().migrate(queue)

        #expect(try await repositories.profile.fetch().defaultChannel == .signal)
        #expect(try await repositories.contacts.fetchAll().first?.preferredChannel == .phoneCall)
    }
}
