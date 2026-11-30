import Foundation
import GRDB
import Testing
@testable import Fondest

/// Schema v7 (`DismissedDuplicatePair`, ARCHITECTURE.md §7; TF-10): fresh
/// creation, the upgrade from v6 and from v1, and a second migrate.
struct DatabaseMigratorV7Tests {

    private static func columns(_ db: Database) throws -> [String: (type: String, notNull: Int, pk: Int)] {
        var found: [String: (type: String, notNull: Int, pk: Int)] = [:]
        for row in try Row.fetchAll(db, sql: "PRAGMA table_info('DismissedDuplicatePair')") {
            found[row["name"] as String] = (row["type"] as String, row["notnull"] as Int, row["pk"] as Int)
        }
        return found
    }

    @Test("Fresh latest schema has DismissedDuplicatePair with a text key and an integer date")
    func freshCreateHasTheDismissedPairTable() async throws {
        let queue = try DatabaseFactory.makeInMemoryDatabase()

        let found = try await queue.read { db in try Self.columns(db) }

        #expect(Set(found.keys) == ["pairKey", "dismissedAt"])
        #expect(found["pairKey"]?.type == "TEXT")
        #expect(found["pairKey"]?.notNull == 1)
        #expect(found["pairKey"]?.pk == 1)
        #expect(found["dismissedAt"]?.type == "INTEGER")
        #expect(found["dismissedAt"]?.notNull == 1)
        let groups = GRDBRepositories(dbQueue: queue).groups
        try await groups.dismissPair("a|b", at: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try await groups.dismissedPairKeys() == ["a|b"])
    }

    @Test("v6 upgrade keeps every contact, group and reminder row and adds an empty table")
    func v6ToV7KeepsEveryRow() async throws {
        let queue = try DatabaseQueue()
        let migrator = FondestSchema.migrator()
        try migrator.migrate(queue, upTo: "v6")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO ContactGroup (id, displayName, primaryContactId, createdAt, createdBy)
                VALUES ('g1', 'Group', 'c1', 1700000000, 'user')
                """)
            try db.execute(sql: """
                INSERT INTO Contact (id, systemContactRef, displayName, preferredChannel, contactGroupId, createdAt)
                VALUES ('c1', 'ref-c1', 'One', 'sms', 'g1', 1700000000),
                       ('c2', 'ref-c2', 'Two', 'email', NULL, 1700000001)
                """)
            try db.execute(sql: """
                INSERT INTO ScheduledReminder (id, contactId, kind, scheduledFor, osNotificationId, state)
                VALUES ('r1', 'c1', 'cadence', 1800000000, 'os-r1', 'pending')
                """)
        }

        try migrator.migrate(queue)

        let (contacts, groups, reminders, dismissed) = try await queue.read { db in
            (
                try Row.fetchAll(db, sql: "SELECT id, contactGroupId FROM Contact ORDER BY id")
                    .map { ($0["id"] as String, $0["contactGroupId"] as String?) },
                try String.fetchAll(db, sql: "SELECT id FROM ContactGroup"),
                try String.fetchAll(db, sql: "SELECT id FROM ScheduledReminder"),
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM DismissedDuplicatePair")
            )
        }
        #expect(contacts.map(\.0) == ["c1", "c2"])
        #expect(contacts.map(\.1) == ["g1", nil])
        #expect(groups == ["g1"])
        #expect(reminders == ["r1"])
        #expect(dismissed == 0)
    }

    @Test("v1 upgrade reaches the latest schema with the table")
    func v1UpgradeToLatestHasTheTable() async throws {
        let queue = try DatabaseQueue()
        let migrator = FondestSchema.migrator()
        try migrator.migrate(queue, upTo: "v1")

        try migrator.migrate(queue)

        let (found, applied) = try await queue.read { db in
            (try Self.columns(db), try FondestSchema.migrator().appliedIdentifiers(db))
        }
        #expect(Set(found.keys) == ["pairKey", "dismissedAt"])
        #expect(applied.contains("v7"))
    }

    @Test("A second launch's migrate keeps a skipped pair")
    func secondMigrateIsANoOp() async throws {
        let queue = try DatabaseQueue()
        try FondestSchema.migrator().migrate(queue)
        let groups = GRDBRepositories(dbQueue: queue).groups
        try await groups.dismissPair("x|y", at: Date(timeIntervalSince1970: 1_800_000_000))

        try FondestSchema.migrator().migrate(queue)

        #expect(try await groups.dismissedPairKeys() == ["x|y"])
        let dismissedAt = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT dismissedAt FROM DismissedDuplicatePair WHERE pairKey = 'x|y'")
        }
        #expect(dismissedAt == 1_800_000_000)
    }
}
