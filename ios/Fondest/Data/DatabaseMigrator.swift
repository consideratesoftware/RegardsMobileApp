import Foundation
import GRDB

/// GRDB schema + migrations for the Fondest local DB (ARCHITECTURE.md §7).
/// Every table + index listed in §7 lands in the `v1` migration.
public enum FondestSchema {

    public static func migrator() -> DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try createV1Tables(db)
            try createV1Indexes(db)
            try seedSingletonRows(db)
        }
        m.registerMigration("v2") { db in
            try migrateToV2(db)
        }
        m.registerMigration("v3") { db in
            try migrateToV3(db)
        }
        m.registerMigration("v4") { db in
            try migrateToV4(db)
        }
        m.registerMigration("v5") { db in
            try migrateToV5(db)
        }
        m.registerMigration("v6") { db in
            try migrateToV6(db)
        }
        m.registerMigration("v7") { db in
            try migrateToV7(db)
        }
        m.registerMigration("v8") { db in
            try migrateToV8(db)
        }
        return m
    }

    // MARK: - v2 columns

    private static func migrateToV2(_ db: Database) throws {
        try db.alter(table: "Contact") { t in
            t.add(column: "phonesJson", .text).notNull().defaults(to: "[]")
            t.add(column: "emailsJson", .text).notNull().defaults(to: "[]")
        }
        try db.alter(table: "ReminderWindow") { t in
            t.add(column: "occasionTime", .text).notNull().defaults(to: "09:00")
            t.add(column: "digestHorizonDays", .integer).notNull().defaults(to: 14)
        }
        try db.alter(table: "UserProfile") { t in
            t.add(column: "trialStartedAt", .integer)
        }

        // v1's seed encoded an Optional at the top level. A nil quiet-hours
        // value therefore became the JSON text `null` instead of SQL NULL
        // (R39). Normalize any such row while v2 is touching the singleton.
        try db.execute(sql: """
            UPDATE ReminderWindow
            SET quietHoursJson = NULL
            WHERE quietHoursJson = 'null'
            """)
    }

    // MARK: - v3 columns

    /// TF-07: `ScheduledReminder.snoozedUntil` keeps Snooze's raw floor apart
    /// from `scheduledFor`, which SchedulingPass resolves into a window slot
    /// (§9). Before v3, only Snooze wrote pending cadence rows, so each one's
    /// `scheduledFor` is the floor it set. Every other row stays NULL: an
    /// occasion row was never a snooze, and a fired, cancelled, or caught-up
    /// row no longer is. The stored strings are literal, so a later rename
    /// of `ReminderKind` or `ReminderState` can't change what v3 does.
    private static func migrateToV3(_ db: Database) throws {
        try db.alter(table: "ScheduledReminder") { t in
            t.add(column: "snoozedUntil", .integer)
        }
        try db.execute(sql: """
            UPDATE ScheduledReminder
            SET snoozedUntil = scheduledFor
            WHERE kind = 'cadence' AND state = 'pending'
            """)
    }

    // MARK: - v4 columns

    /// TF-07e: `ScheduledReminder.firedCycle` records the cycle a row belongs
    /// to, so a clock set back can't re-arm a fired row, except in the cases
    /// §9 "Notification fired" names (§7; R68, R69). No default and no
    /// backfill: NULL means "no cycle recorded", and that is true of every
    /// row written before v4. Main's builds never write a `fired` row, and no
    /// build has delivered a notification: the R57 gate (§19) holds
    /// scheduling until TF-07e slice 4 wires delivery. So no stored row
    /// belongs to a delivered cycle.
    private static func migrateToV4(_ db: Database) throws {
        try db.alter(table: "ScheduledReminder") { t in
            t.add(column: "firedCycle", .integer)
        }
    }

    // MARK: - v5 columns

    /// TF-08: `UserProfile.defaultChannel` is the global default channel
    /// (R58). It starts as `sms`. No build has let a user choose a contact's
    /// channel, so every stored `phone_call` contact came from the importer's
    /// old rule. They move to `sms` so they follow the new default. The
    /// strings are literal so a later rename can't change what v5 does.
    private static func migrateToV5(_ db: Database) throws {
        try db.alter(table: "UserProfile") { t in
            t.add(column: "defaultChannel", .text).notNull().defaults(to: "sms")
        }
        try db.execute(sql: "UPDATE Contact SET preferredChannel = 'sms' WHERE preferredChannel = 'phone_call'")
    }

    // MARK: - v6 columns

    /// TF-09: `Contact.preferredChannelChosen` is 1 when the user picked this
    /// contact's channel in Contact Detail's channel sheet (R58). A default
    /// change skips a chosen contact. No backfill: no build before v6 let a
    /// user choose a contact's channel, so every stored channel is derived.
    private static func migrateToV6(_ db: Database) throws {
        try db.alter(table: "Contact") { t in
            t.add(column: "preferredChannelChosen", .boolean).notNull().defaults(to: false)
        }
    }

    // MARK: - v7 tables

    /// TF-10: `DismissedDuplicatePair` keeps each duplicate suggestion the
    /// user skipped in Merge Duplicates, so it doesn't come back. `pairKey`
    /// is the 2 local contact ids, sorted and joined by "|". It holds no
    /// contact data.
    private static func migrateToV7(_ db: Database) throws {
        try db.create(table: "DismissedDuplicatePair") { t in
            t.column("pairKey", .text).notNull().primaryKey()
            t.column("dismissedAt", .integer).notNull()
        }
    }

    // MARK: - v8 columns

    /// TF-12: `Contact.givenName` is the Contacts given name, for the first
    /// names notification copy uses (§9 contract 5). No backfill: splitting
    /// `displayName` is wrong for family-first names. The first authorized
    /// reconcile fills it through the field-scoped write, and until then
    /// copy falls back to `displayName`.
    private static func migrateToV8(_ db: Database) throws {
        try db.alter(table: "Contact") { t in
            t.add(column: "givenName", .text).notNull().defaults(to: "")
        }
    }

    // MARK: - v1 tables

    private static func createV1Tables(_ db: Database) throws {
        try db.create(table: "ContactGroup") { t in
            t.column("id", .text).primaryKey()
            t.column("displayName", .text).notNull()
            t.column("primaryContactId", .text).notNull()
            t.column("createdAt", .integer).notNull()
            t.column("createdBy", .text).notNull()
        }

        try db.create(table: "Contact") { t in
            t.column("id", .text).primaryKey()
            t.column("systemContactRef", .text).notNull().unique()
            t.column("displayName", .text).notNull()
            t.column("photoRef", .text)
            t.column("tracked", .boolean).notNull().defaults(to: false)
            t.column("cadenceDays", .integer)
            t.column("priorityTier", .integer).notNull().defaults(to: 2)
            t.column("preferredChannel", .text).notNull()
            t.column("preferredChannelValue", .text).notNull().defaults(to: "")
            t.column("reminderWindowOverride", .text)       // JSON blob
            t.column("lastInteractedAt", .integer)           // epoch seconds
            t.column("notes", .text).notNull().defaults(to: "")
            t.column("contactGroupId", .text)
                .references("ContactGroup", onDelete: .setNull)
            t.column("createdAt", .integer).notNull()
            t.column("archivedAt", .integer)
        }

        try db.create(table: "ReminderWindow") { t in
            t.column("id", .integer).primaryKey()
            t.check(sql: "id = 1")
            t.column("allowedDaysMask", .integer).notNull()
            t.column("allowedTimeRangesJson", .text).notNull()
            t.column("quietHoursJson", .text)
            t.column("timezone", .text).notNull()
        }

        try db.create(table: "ScheduledReminder") { t in
            t.column("id", .text).primaryKey()
            t.column("contactId", .text).notNull()
                .references("Contact", onDelete: .cascade)
            t.column("kind", .text).notNull()
            t.column("occasionDate", .text)
            t.column("occasionLabel", .text)
            t.column("scheduledFor", .integer).notNull()
            t.column("osNotificationId", .text).notNull()
            t.column("state", .text).notNull()
        }

        try db.create(table: "InteractionLog") { t in
            t.column("id", .text).primaryKey()
            t.column("contactId", .text).notNull()
                .references("Contact", onDelete: .cascade)
            t.column("occurredAt", .integer).notNull()
            t.column("source", .text).notNull()
            t.column("channel", .text)
        }

        try db.create(table: "UserProfile") { t in
            t.column("id", .integer).primaryKey()
            t.check(sql: "id = 1")
            t.column("onboardingCompletedAt", .integer)
            t.column("entitlementTier", .text).notNull()
            t.column("entitlementRefreshedAt", .integer).notNull()
        }
    }

    // MARK: - v1 indexes

    private static func createV1Indexes(_ db: Database) throws {
        try db.create(indexOn: "Contact", columns: ["tracked", "archivedAt"])
        try db.create(indexOn: "Contact", columns: ["contactGroupId"])
        try db.create(indexOn: "ScheduledReminder", columns: ["state", "scheduledFor"])
    }

    // MARK: - Singleton rows

    private static func seedSingletonRows(_ db: Database) throws {
        // v1 encoded nil quiet hours as JSON `null`; the append-only v2
        // migration below normalizes that legacy seed to SQL NULL (R39).
        let window = ReminderWindow.defaultV1(timezone: TimeZone.current)
        try db.execute(literal: """
            INSERT INTO ReminderWindow (id, allowedDaysMask, allowedTimeRangesJson, quietHoursJson, timezone)
            VALUES (1, \(window.allowedDays.rawValue),
                    \(try JSONEncoder().jsonStringEncoded(window.allowedTimeRanges)),
                    \(try JSONEncoder().jsonStringEncoded(window.quietHours)),
                    \(window.timezoneIdentifier))
            """)

        // Default UserProfile.
        let profile = UserProfile()
        let tier = profile.entitlementTier.rawValue
        let refreshedAt = Int(profile.entitlementRefreshedAt.timeIntervalSince1970)
        try db.execute(literal: """
            INSERT INTO UserProfile
                (id, onboardingCompletedAt, entitlementTier, entitlementRefreshedAt)
            VALUES (1, NULL, \(tier), \(refreshedAt))
            """)
    }
}

// MARK: - JSON helper

extension JSONEncoder {
    fileprivate func jsonStringEncoded<T: Encodable>(_ value: T) throws -> String {
        try Self.fondestJSONString(from: encode(value))
    }

    static func fondestJSONString(from data: Data) throws -> String {
        guard let json = String(data: data, encoding: .utf8) else {
            throw DataError.invalidJSONEncoding
        }
        return json
    }
}
