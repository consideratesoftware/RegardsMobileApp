import Foundation
import GRDB
import Testing
@testable import Regards

/// What only the database backend of the data seam can show (TF-15): the
/// export covers every migrated table with its stored values, and the erase
/// leaves the file as a fresh migrate leaves it.
struct AppDataGRDBTests {
    static func repositories(_ database: DatabaseQueue) -> RepositoryContractRepositories {
        let repositories = GRDBRepositories(dbQueue: database)
        return RepositoryContractRepositories(
            contacts: repositories.contacts,
            groups: repositories.groups,
            reminders: repositories.reminders,
            interactions: repositories.interactions,
            window: repositories.window,
            profile: repositories.profile,
            data: GRDBAppDataRepository(dbQueue: database)
        )
    }

    static func exportObject(_ data: any AppDataRepository) async throws -> [String: Any] {
        let json = try await data.exportJSON(exportedAt: Date(timeIntervalSince1970: 1_800_000_000))
        return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    }

    /// A table added by v9 fails this until the mock export and the test's
    /// 7 names are updated.
    @Test("The export's tables are exactly the migrated tables, and the mock matches")
    func exportCoversEveryMigratedTable() async throws {
        let database = try DatabaseFactory.makeInMemoryDatabase()
        let object = try await Self.exportObject(GRDBAppDataRepository(dbQueue: database))
        let tables = try #require(object["tables"] as? [String: Any])
        let migrated = try await database.read { db in try GRDBAppDataRepository.userTables(db) }

        #expect(Set(tables.keys) == Set(migrated))
        #expect(Set(migrated) == AppDataContractTests.tableNames)
        #expect(object["schema"] as? String == "v8")
        let mock = try await Self.exportObject(MockRepositories().data)
        #expect(mock["schema"] as? String == object["schema"] as? String)
        #expect(Set(try #require(mock["tables"] as? [String: Any]).keys) == Set(tables.keys))
    }

    /// Pin. The schema label is the last applied migration of the reopened file.
    @Test("An export after a part-way migration and a reopen reports v8")
    func anExportAfterAPartWayMigrationAndAReopenReportsV8() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataGRDBTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) } // `try?`: a leftover temp folder fails nothing.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("partway.sqlite").path
        var queue: DatabaseQueue? = try DatabaseQueue(path: path)
        try RegardsSchema.migrator().migrate(try #require(queue), upTo: "v5")
        queue = nil

        let reopened = try DatabaseQueue(path: path)
        try RegardsSchema.migrator().migrate(reopened)
        let object = try await Self.exportObject(GRDBAppDataRepository(dbQueue: reopened))

        #expect(object["schema"] as? String == "v8")
    }

    @Test("After an erase every table matches a fresh database, except the kept trial values")
    func eraseMatchesAFreshDatabase() async throws {
        let database = try DatabaseFactory.makeInMemoryDatabase()
        let repositories = Self.repositories(database)
        try await seedOneRowPerTable(repositories)
        let fresh = Self.repositories(try DatabaseFactory.makeInMemoryDatabase())

        try await repositories.data.eraseAll()

        for name in try await database.read({ db in try GRDBAppDataRepository.userTables(db) })
        where !GRDBAppDataRepository.singletonTables.contains(name) {
            let count = try await database.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(name.quotedDatabaseIdentifier)") ?? -1
            }
            #expect(count == 0, "\(name) has \(count) rows")
        }
        #expect(try await repositories.window.fetchGlobal() == fresh.window.fetchGlobal())
        var expected = try await fresh.profile.fetch()
        let erased = try await repositories.profile.fetch()
        expected.trialStartedAt = AppDataContractTests.trialStart
        expected.entitlementTier = .trial
        expected.entitlementRefreshedAt = Date(timeIntervalSince1970: 1_790_000_100)
        #expect(erased == expected)
    }

    @Test("After an erase the database file holds no deleted contact text")
    func eraseLeavesNoContactTextInTheFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataGRDBTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) } // `try?`: a leftover temp folder fails nothing.
        let database = try DatabaseFactory.makeDatabase(
            applicationSupportDirectory: root, fileName: "erase.sqlite")
        let repositories = Self.repositories(database)
        let contact = Contact(
            systemContactRef: "erase-file", displayName: "Zebediah Quux", tracked: true, notes: "Xylophonic marmalade")
        try await repositories.contacts.upsert(contact)
        let file = root.appendingPathComponent("Regards/erase.sqlite")
        func fileHolds(_ word: String) throws -> Bool {
            try Data(contentsOf: file).range(of: Data(word.utf8)) != nil
        }
        #expect(try fileHolds("Zebediah"))

        try await repositories.data.eraseAll()

        #expect(try !fileHolds("Zebediah"))
        #expect(try !fileHolds("Xylophonic"))
    }

    @Test("The export keeps stored values as they are, a row no record can read included")
    func exportKeepsStoredValuesAndCorruptRows() async throws {
        let database = try DatabaseFactory.makeInMemoryDatabase()
        let repositories = Self.repositories(database)
        let contact = Contact(
            systemContactRef: "export-raw", displayName: "Raw Values", phoneNumbers: ["+1 555 0100"],
            createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        try await repositories.contacts.upsert(contact)
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO ScheduledReminder (id, contactId, kind, scheduledFor, osNotificationId, state)
                VALUES ('corrupt-row', ?, 'not-a-kind', 1800000000, 'corrupt', 'pending')
                """, arguments: [contact.id.uuidString])
        }

        let tables = try #require(try await Self.exportObject(repositories.data)["tables"] as? [String: [Any]])

        let row = try #require(tables["Contact"]?.first as? [String: Any])
        #expect(row["createdAt"] as? Int == 1_790_000_000)
        #expect(row["photoRef"] is NSNull)
        #expect(row["phonesJson"] as? String == "[\"+1 555 0100\"]")
        let reminders = try #require(tables["ScheduledReminder"] as? [[String: Any]])
        #expect(reminders.map { $0["kind"] as? String } == ["not-a-kind"])
    }

    @Test("A write that fails inside the erase leaves every row")
    func failedEraseChangesNothing() async throws {
        let database = try DatabaseFactory.makeInMemoryDatabase()
        let repositories = Self.repositories(database)
        try await seedOneRowPerTable(repositories)
        // Sorted by name, DismissedDuplicatePair is deleted after Contact and ContactGroup.
        try await database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER refuseErase BEFORE DELETE ON DismissedDuplicatePair
                BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }
        let before = try await repositories.data.exportJSON(exportedAt: Date(timeIntervalSince1970: 0))

        await #expect(throws: (any Error).self) { try await repositories.data.eraseAll() }

        let after = try await repositories.data.exportJSON(exportedAt: Date(timeIntervalSince1970: 0))
        #expect(after == before)
        #expect(try await repositories.contacts.fetchAll().count == 1)
    }
}
