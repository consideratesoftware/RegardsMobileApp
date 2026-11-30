import Foundation
import GRDB
import Testing
@testable import Fondest

/// Schema v6 (`Contact.preferredChannelChosen`, ARCHITECTURE.md §7; R58):
/// fresh creation, the upgrade from v5 and from v1, and a second migrate.
/// No backfill: no build before v6 let a user choose a contact's channel.
struct DatabaseMigratorV6Tests {

    private static func insertSeed(_ db: Database, id: String, channel: String, value: String) throws {
        try db.execute(
            sql: """
                INSERT INTO Contact
                    (id, systemContactRef, displayName, preferredChannel, preferredChannelValue, createdAt)
                VALUES (?, ?, 'Seed', ?, ?, 1700000000)
                """,
            arguments: [id, "ref-\(id)", channel, value])
    }

    @Test("Fresh latest schema has a BOOLEAN NOT NULL preferredChannelChosen defaulting to 0")
    func freshCreateHasAnUnchosenChannelFlag() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()

        let column = try await queue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info('Contact')")
                .first { ($0["name"] as String) == "preferredChannelChosen" }
                .map { row in
                    (type: row["type"] as String,
                     notNull: row["notnull"] as Int,
                     defaultValue: row["dflt_value"] as String?)
                }
        }
        let found = try #require(column, "Contact has no preferredChannelChosen column")
        #expect(found.type == "BOOLEAN")
        #expect(found.notNull == 1)
        #expect(found.defaultValue == "0")
        let contact = Contact(systemContactRef: "fresh-v6", displayName: "Fresh")
        let repositories = GRDBRepositories(dbQueue: queue)
        try await repositories.contacts.upsert(contact)
        #expect(try await repositories.contacts.fetch(id: contact.id)?.preferredChannelIsChosen == false)
    }

    @Test("v5 upgrade leaves every contact unchosen with its channel and value unchanged")
    func v5ToV6LeavesEveryContactUnchosen() async throws {
        let queue = try DatabaseQueue()
        let migrator = FondestSchema.migrator()
        try migrator.migrate(queue, upTo: "v5")
        try await queue.write { db in
            try Self.insertSeed(db, id: "c1", channel: "sms", value: "+15555550101")
            try Self.insertSeed(db, id: "c2", channel: "whatsapp", value: "+15555550102")
            try Self.insertSeed(db, id: "c3", channel: "in_person", value: "")
        }

        try migrator.migrate(queue)

        let stored = try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, preferredChannel, preferredChannelValue, preferredChannelChosen FROM Contact ORDER BY id
                """)
                .map {
                    ($0["id"] as String, $0["preferredChannel"] as String,
                     $0["preferredChannelValue"] as String, $0["preferredChannelChosen"] as Int)
                }
        }
        #expect(stored.map(\.0) == ["c1", "c2", "c3"])
        #expect(stored.map(\.1) == ["sms", "whatsapp", "in_person"])
        #expect(stored.map(\.2) == ["+15555550101", "+15555550102", ""])
        #expect(stored.map(\.3) == [0, 0, 0])
    }

    @Test("v1 upgrade reaches the latest schema with the flag, and the contact reads unchosen")
    func v1UpgradeToLatestHasTheFlag() async throws {
        let queue = try DatabaseQueue()
        let migrator = FondestSchema.migrator()
        try migrator.migrate(queue, upTo: "v1")
        try await queue.write { db in
            try Self.insertSeed(db, id: "00000000-0000-0000-0000-000000000001", channel: "phone_call", value: "")
        }

        try migrator.migrate(queue)

        let contact = try #require(try await GRDBRepositories(dbQueue: queue).contacts.fetchAll().first)
        #expect(contact.preferredChannelIsChosen == false)
        #expect(contact.preferredChannel == .sms)
        let applied = try await queue.read { db in try FondestSchema.migrator().appliedIdentifiers(db) }
        #expect(applied.contains("v6"))
    }

    @Test("A second launch's migrate keeps a chosen channel")
    func chosenFlagSurvivesASecondMigrate() async throws {
        let queue = try DatabaseQueue()
        try FondestSchema.migrator().migrate(queue)
        let contacts = GRDBRepositories(dbQueue: queue).contacts
        let contact = Contact(
            systemContactRef: "second-migrate", displayName: "Kept",
            preferredChannel: .sms, preferredChannelValue: "+15555550101", phoneNumbers: ["+15555550101"]
        )
        try await contacts.upsert(contact)
        #expect(try await contacts.choosePreferredChannel(
            id: contact.id, channel: .whatsapp, value: "+15555550101", chosen: true))

        try FondestSchema.migrator().migrate(queue)

        let reloaded = try #require(try await contacts.fetch(id: contact.id))
        #expect(reloaded.preferredChannelIsChosen)
        #expect(reloaded.preferredChannel == .whatsapp)
    }
}
