import Foundation
import GRDB

/// Export and erase over the whole database (TF-15). Both read the table list
/// from `sqlite_master`, so a table a later migration adds is exported and
/// erased with no change here.
struct GRDBAppDataRepository: AppDataRepository {
    let dbQueue: DatabaseQueue

    /// The 2 tables that always hold exactly 1 row (`id = 1`). Erase resets
    /// them instead of deleting them.
    static let singletonTables: Set<String> = ["ReminderWindow", "UserProfile"]

    /// One read, so every table comes from the same transaction. Each row is
    /// its stored values: integer and real as numbers, text as strings (a JSON
    /// column stays a string), NULL as null, and a blob as base64 text. Raw
    /// rows, so a row no record can decode is still exported.
    func exportJSON(exportedAt: Date) async throws -> Data {
        try await dbQueue.read { db in
            var tables: [String: Any] = [:]
            for name in try Self.userTables(db) {
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(name.quotedDatabaseIdentifier) ORDER BY rowid")
                tables[name] = rows.map(Self.jsonObject)
            }
            let export: [String: Any] = [
                "exportedAt": exportedAt.ISO8601Format(),
                "schema": try RegardsSchema.migrator().appliedMigrations(db).last ?? "",
                "tables": tables,
            ]
            return try JSONSerialization.data(withJSONObject: export, options: [.prettyPrinted, .sortedKeys])
        }
    }

    /// One write transaction, so a throw leaves every row as it was. After the
    /// commit, `VACUUM` rebuilds the file, so no deleted contact text stays in
    /// its free pages. A failed `VACUUM` is logged and the erase still counts:
    /// the rows are gone, and the next erase or SQLite's own page reuse
    /// overwrites them.
    func eraseAll() async throws {
        let window = try ReminderWindowRecord(from: .defaultV1(timezone: .current))
        try await dbQueue.write { db in
            for name in try Self.userTables(db) where !Self.singletonTables.contains(name) {
                try db.execute(sql: "DELETE FROM \(name.quotedDatabaseIdentifier)")
            }
            try window.save(db)
            // `trialStartedAt`, `entitlementTier` and `entitlementRefreshedAt` stay (TF-15 decision 1).
            try db.execute(sql: "UPDATE UserProfile SET onboardingCompletedAt = NULL, defaultChannel = 'sms'")
        }
        do {
            try await dbQueue.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
        } catch {
            // The type only: an error can carry row values.
            let errorType = String(describing: type(of: error))
            Self.log.error("vacuum after erase failed: \(errorType, privacy: .public)")
        }
    }

    /// Every table the app's migrations made, by name.
    static func userTables(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master
            WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'
            ORDER BY name
            """)
    }

    private static func jsonObject(_ row: Row) -> [String: Any] {
        var object: [String: Any] = [:]
        for (column, value) in row {
            switch value.storage {
            case .null: object[column] = NSNull()
            case .int64(let number): object[column] = number
            case .double(let number): object[column] = number
            case .string(let text): object[column] = text
            case .blob(let bytes): object[column] = bytes.base64EncodedString()
            }
        }
        return object
    }

    private static let log = RegardsLogger.feature("AppData")
}
