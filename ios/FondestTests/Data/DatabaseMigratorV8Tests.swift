import Foundation
import GRDB
import Testing
@testable import Regards

/// Schema v8 (`Contact.givenName`, ARCHITECTURE.md §7; TF-12): fresh
/// creation, the upgrade from v7 and from v1, a second migrate, and the
/// round trip through each repository backend.
struct DatabaseMigratorV8Tests {
    private static let leiaId = "00000000-0000-0000-0000-000000000801"
    private static let lukeId = "00000000-0000-0000-0000-000000000802"

    private static func givenNameColumn(_ db: Database) throws -> Row? {
        try Row.fetchAll(db, sql: "PRAGMA table_info('Contact')").first { ($0["name"] as String) == "givenName" }
    }

    @Test("Fresh latest schema has a text, not-null givenName defaulting to empty")
    func freshCreateHasAGivenNameColumn() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()

        let column = try await queue.read { db in try Self.givenNameColumn(db) }

        let found = try #require(column)
        #expect(found["type"] as String == "TEXT")
        #expect(found["notnull"] as Int == 1)
        #expect(found["dflt_value"] as String == "''")
    }

    @Test("v7 upgrade keeps every contact and gives each an empty given name")
    func v7ToV8KeepsEveryContactWithAnEmptyGivenName() async throws {
        let queue = try DatabaseQueue()
        let migrator = RegardsSchema.migrator()
        try migrator.migrate(queue, upTo: "v7")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO Contact (id, systemContactRef, displayName, preferredChannel, notes, createdAt)
                VALUES ('\(Self.leiaId)', 'ref-c1', 'Leia Organa', 'sms', 'kept', 1700000000),
                       ('\(Self.lukeId)', 'ref-c2', 'Luke Skywalker', 'email', '', 1700000001)
                """)
            try db.execute(sql: """
                INSERT INTO ScheduledReminder (id, contactId, kind, scheduledFor, osNotificationId, state)
                VALUES ('r1', '\(Self.leiaId)', 'cadence', 1800000000, 'os-r1', 'pending')
                """)
        }

        try migrator.migrate(queue)

        let (contacts, reminders) = try await queue.read { db in
            (
                try Row.fetchAll(db, sql: "SELECT id, displayName, givenName, notes FROM Contact ORDER BY id")
                    .map { [$0["id"] as String, $0["displayName"] as String, $0["givenName"] as String,
                            $0["notes"] as String] },
                try String.fetchAll(db, sql: "SELECT id FROM ScheduledReminder")
            )
        }
        #expect(contacts == [[Self.leiaId, "Leia Organa", "", "kept"], [Self.lukeId, "Luke Skywalker", "", ""]])
        #expect(reminders == ["r1"])
        let decoded = try await GRDBRepositories(dbQueue: queue).contacts.fetchAll()
        #expect(decoded.map(\.firstName).sorted() == ["Leia Organa", "Luke Skywalker"])
    }

    @Test("v1 upgrade reaches the latest schema with the column")
    func v1UpgradeToLatestHasGivenName() async throws {
        let queue = try DatabaseQueue()
        let migrator = RegardsSchema.migrator()
        try migrator.migrate(queue, upTo: "v1")

        try migrator.migrate(queue)

        let (column, applied) = try await queue.read { db in
            (try Self.givenNameColumn(db), try RegardsSchema.migrator().appliedIdentifiers(db))
        }
        #expect(column != nil)
        #expect(applied.contains("v8"))
    }

    @Test("A second launch's migrate keeps a stored given name")
    func secondMigrateKeepsAStoredGivenName() async throws {
        let queue = try DatabaseQueue()
        try RegardsSchema.migrator().migrate(queue)
        let contacts = GRDBRepositories(dbQueue: queue).contacts
        let leia = Contact(systemContactRef: "v8-leia", displayName: "Leia Organa", givenName: "Leia")
        try await contacts.upsert(leia)

        try RegardsSchema.migrator().migrate(queue)

        #expect(try await contacts.fetch(id: leia.id)?.givenName == "Leia")
    }

    @Test("The given name round-trips through the repository", arguments: RepositoryContractBackend.allCases)
    func givenNameRoundTripsThroughTheRepository(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        var leia = contractContact(id: try contractUUID(181), suffix: "given-name")
        leia.givenName = "Contract"

        try await repositories.contacts.upsert(leia)

        let stored = try #require(try await repositories.contacts.fetch(id: leia.id))
        #expect(stored.givenName == "Contract")
        #expect(try await repositories.contacts.fetchAll().first { $0.id == leia.id }?.firstName == "Contract")
    }
}
