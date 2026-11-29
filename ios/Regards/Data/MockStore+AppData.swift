import Foundation

/// The mock backend's export and erase (TF-15), split out of
/// `MockRepositories.swift` at the lint length limit. It mirrors
/// `GRDBAppDataRepository` from the stored domain values.
struct MockAppDataRepository: AppDataRepository {
    let store: MockStore
    /// The window the mock was built with, which a fresh mock backend returns.
    /// Erase restores it, as GRDB's erase restores a fresh database's window.
    let initialWindow: ReminderWindow

    func exportJSON(exportedAt: Date) async throws -> Data {
        try await store.exportJSON(exportedAt: exportedAt)
    }

    func eraseAll() async throws {
        await store.eraseAll(window: initialWindow)
    }
}

extension MockStore {
    /// The same 7 table keys as the GRDB export at v8, each row encoded
    /// through its GRDB record so the column names match. The mock has no
    /// migrations, so `schema` is written here; `AppDataGRDBTests` checks it
    /// equals the GRDB export's.
    func exportJSON(exportedAt: Date) throws -> Data {
        let tables: [String: Any] = [
            "Contact": try Self.rows(contacts.values.sorted { $0.id.uuidString < $1.id.uuidString }
                .map { try ContactRecord(from: $0) }),
            "ContactGroup": try Self.rows(groups.values.sorted { $0.id.uuidString < $1.id.uuidString }
                .map { ContactGroupRecord(from: $0) }),
            "DismissedDuplicatePair": try Self.rows(dismissedPairs.sorted { $0.key < $1.key }
                .map { DismissedDuplicatePairRecord(
                    pairKey: $0.key, dismissedAt: Int($0.value.timeIntervalSince1970)) }),
            "InteractionLog": try Self.rows(interactions.values.sorted { $0.id.uuidString < $1.id.uuidString }
                .map { InteractionLogRecord(from: $0) }),
            "ReminderWindow": try Self.rows([ReminderWindowRecord(from: window)]),
            "ScheduledReminder": try Self.rows(reminders.values.sorted { $0.id.uuidString < $1.id.uuidString }
                .map { ScheduledReminderRecord(from: $0) }),
            "UserProfile": try Self.rows([UserProfileRecord(from: profile)]),
        ]
        let export: [String: Any] = ["exportedAt": exportedAt.ISO8601Format(), "schema": "v8", "tables": tables]
        return try JSONSerialization.data(withJSONObject: export, options: [.prettyPrinted, .sortedKeys])
    }

    /// Empties every collection, restores `window`, and resets the profile as
    /// GRDB's erase does, keeping the trial start and the stored tier. Both
    /// observations hear it, as GRDB's do after the erase commits.
    func eraseAll(window initialWindow: ReminderWindow) {
        contacts = [:]
        groups = [:]
        dismissedPairs = [:]
        reminders = [:]
        interactions = [:]
        corruptionDiagnostics = []
        window = initialWindow
        profile.onboardingCompletedAt = nil
        profile.defaultChannel = .sms
        broadcastTrackedChange()
        broadcastScheduleChange()
    }

    private nonisolated static func rows<Record: Encodable>(_ records: [Record]) throws -> [Any] {
        try records.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
    }
}
