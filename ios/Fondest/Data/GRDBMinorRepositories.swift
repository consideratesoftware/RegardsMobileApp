import Foundation
import GRDB

// The smaller GRDB repository implementations — split out of
// `Repositories.swift` to keep that file under the lint length limit.
// `GRDBContactRepository` (the largest, and the one carrying
// `observeTracked()`) stays there; its field-scoped writes live in
// `GRDBContactRepository+FieldWrites.swift`.

struct GRDBContactGroupRepository: ContactGroupRepository {
    let dbQueue: DatabaseQueue

    func fetchAll() async throws -> [ContactGroup] {
        try await dbQueue.read { db in
            try ContactGroupRecord.fetchAll(db).map { try $0.toDomain() }
        }
    }

    func fetch(id: UUID) async throws -> ContactGroup? {
        try await dbQueue.read { db in
            try ContactGroupRecord.fetchOne(db, key: id.uuidString).map { try $0.toDomain() }
        }
    }

    func upsert(_ group: ContactGroup) async throws {
        let record = ContactGroupRecord(from: group)
        try await dbQueue.write { db in try record.save(db) }
    }

    func delete(id: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE Contact SET contactGroupId = NULL WHERE contactGroupId = ?",
                arguments: [id.uuidString])
            _ = try ContactGroupRecord.deleteOne(db, key: id.uuidString)
        }
    }

    /// One write transaction: a throw rolls back the group row and every
    /// member update, so a refused merge writes nothing.
    func merge(_ group: ContactGroup, memberIds: [UUID]) async throws {
        let ids = Set(memberIds).map(\.uuidString)
        guard ids.count >= 2, ids.contains(group.primaryContactId.uuidString) else {
            throw ContactGroupWriteError.memberUnavailable
        }
        let record = ContactGroupRecord(from: group)
        try await dbQueue.write { db in
            let active = try ContactRecord
                .filter(ids.contains(Column("id")) && Column("archivedAt") == nil)
                .fetchCount(db)
            guard active == ids.count else { throw ContactGroupWriteError.memberUnavailable }
            try record.save(db)
            try ContactRecord
                .filter(ids.contains(Column("id")))
                .updateAll(db, Column("contactGroupId").set(to: group.id.uuidString))
        }
    }

    func dismissedPairKeys() async throws -> Set<String> {
        try await dbQueue.read { db in
            Set(try String.fetchAll(db, sql: "SELECT pairKey FROM DismissedDuplicatePair"))
        }
    }

    func dismissPair(_ pairKey: String, at date: Date) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO DismissedDuplicatePair (pairKey, dismissedAt) VALUES (?, ?)",
                arguments: [pairKey, Int(date.timeIntervalSince1970)])
        }
    }
}

struct GRDBReminderRepository: ReminderRepository {
    let dbQueue: DatabaseQueue

    func fetchAllPending() async throws -> [ScheduledReminder] {
        try await dbQueue.read { db in
            try ScheduledReminderRecord
                .filter(Column("state") == ReminderState.pending.rawValue)
                .order(Column("scheduledFor"), Column("id"))
                .fetchAll(db)
                .map { try $0.toDomain() }
        }
    }

    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        try await dbQueue.read { db in
            try ScheduledReminderRecord
                .filter(Column("contactId") == contactId.uuidString
                        && Column("state") == ReminderState.pending.rawValue)
                .order(Column("scheduledFor"), Column("id"))
                .fetchAll(db)
                .map { try $0.toDomain() }
        }
    }

    func upsert(_ reminder: ScheduledReminder) async throws {
        let record = ScheduledReminderRecord(from: reminder)
        try await dbQueue.write { db in try record.save(db) }
    }

    func updateState(id: UUID, state: ReminderState) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE ScheduledReminder SET state = ? WHERE id = ?",
                arguments: [state.rawValue, id.uuidString])
        }
    }

    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE ScheduledReminder SET state = ? WHERE id = ? AND state = ?",
                arguments: [to.rawValue, id.uuidString, from.rawValue])
            return db.changesCount > 0
        }
    }

    func delete(id: UUID) async throws {
        try await dbQueue.write { db in
            _ = try ScheduledReminderRecord.deleteOne(db, key: id.uuidString)
        }
    }

    /// One `ValueObservation`, so the contacts, rows and window all come from
    /// the same transaction. GRDB re-runs the read after any write to those
    /// three tables; `removeDuplicates()` drops a result equal to the last
    /// one, which is the mock's rule too.
    /// `GRDBContactRepository.observeTracked()` explains the `CancellableBox`
    /// and the buffering.
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> {
        let observation = ValueObservation
            .tracking { db in try Self.readSchedule(db) }
            .removeDuplicates()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let box = CancellableBox()
            continuation.onTermination = { _ in box.cancel() }
            let cancellable = observation.start(
                in: dbQueue,
                onError: { _ in continuation.finish() },
                onChange: { snapshot in continuation.yield(snapshot) }
            )
            box.set(cancellable)
        }
    }

    /// The same read as one `observeSchedule()` emission. `dbQueue.read` runs
    /// off the main queue; observation emissions arrive on main.
    func fetchSchedule() async throws -> ScheduleSnapshot {
        try await dbQueue.read { db in try Self.readSchedule(db) }
    }

    private static func readSchedule(_ db: Database) throws -> ScheduleSnapshot {
        // `try?` drops only a row that fails to decode, the per-row tolerance
        // `observeTracked()` has (R50); the error itself has nowhere to go
        // that a screen could show. The id filter then drops that contact's
        // rows too, so no row outlives its contact in the snapshot.
        let contacts = try ContactRecord
            .filter(Column("tracked") == true && Column("archivedAt") == nil)
            .order(Column("id"))
            .fetchAll(db)
            .compactMap { try? $0.toDomain() }
        let contactIds = Set(contacts.map(\.id))
        // Pending and fired rows of any kind, and cancelled occasion rows: a cancelled occasion row keeps
        // `firedCycle`, which the pass's occasion hold reads after an untrack (R69).
        let states = [ReminderState.pending.rawValue, ReminderState.fired.rawValue]
        let cancelledOccasion = Column("state") == ReminderState.cancelled.rawValue
            && Column("kind") != ReminderKind.cadence.rawValue
        let reminders = try ScheduledReminderRecord
            .filter(states.contains(Column("state")) || cancelledOccasion)
            .order(Column("scheduledFor"), Column("id"))
            .fetchAll(db)
            .compactMap { try? $0.toDomain() }
            .filter { contactIds.contains($0.contactId) }
        guard let window = try ReminderWindowRecord.fetchOne(db, key: 1) else {
            throw DataError.notFound
        }
        // TF-10: groups and their cards, tracked or not, archived or not
        // (an archived card's interactions still count toward its group's
        // anchor), with the same per-row `try?` tolerance as the contacts
        // above. Reading them here puts ContactGroup in the observed region,
        // so a group write emits.
        let groups = try ContactGroupRecord
            .order(Column("id"))
            .fetchAll(db)
            .compactMap { try? $0.toDomain() }
        let groupMembers = try ContactRecord
            .filter(Column("contactGroupId") != nil)
            .order(Column("id"))
            .fetchAll(db)
            .compactMap { try? $0.toDomain() }
        return ScheduleSnapshot(
            contacts: contacts, reminders: reminders, window: try window.toDomain(),
            groups: groups, groupMembers: groupMembers
        )
    }
}

struct GRDBInteractionRepository: InteractionRepository {
    let dbQueue: DatabaseQueue

    func fetchRecent(forContact contactId: UUID, limit: Int) async throws -> [InteractionLog] {
        guard limit > 0 else { return [] }
        return try await dbQueue.read { db in
            try InteractionLogRecord
                .filter(Column("contactId") == contactId.uuidString)
                .order(Column("occurredAt").desc, Column("id"))
                .limit(limit)
                .fetchAll(db)
                .map { try $0.toDomain() }
        }
    }

    func append(_ log: InteractionLog) async throws {
        let record = InteractionLogRecord(from: log)
        try await dbQueue.write { db in try record.insert(db) }
    }
}

struct GRDBReminderWindowRepository: ReminderWindowRepository {
    let dbQueue: DatabaseQueue

    func fetchGlobal() async throws -> ReminderWindow {
        try await dbQueue.read { db in
            guard let rec = try ReminderWindowRecord.fetchOne(db, key: 1) else {
                throw DataError.notFound
            }
            return try rec.toDomain()
        }
    }

    func saveGlobal(_ window: ReminderWindow) async throws {
        try window.validate()
        let record = try ReminderWindowRecord(from: window)
        try await dbQueue.write { db in try record.save(db) }
    }
}

struct GRDBUserProfileRepository: UserProfileRepository {
    let dbQueue: DatabaseQueue

    func fetch() async throws -> UserProfile {
        try await dbQueue.read { db in
            guard let rec = try UserProfileRecord.fetchOne(db, key: 1) else {
                throw DataError.notFound
            }
            return rec.toDomain()
        }
    }

    func save(_ profile: UserProfile) async throws {
        let record = UserProfileRecord(from: profile)
        try await dbQueue.write { db in try record.save(db) }
    }
}
