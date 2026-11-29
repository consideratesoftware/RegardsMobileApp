import Foundation
import GRDB

// Repository protocols — the "seam" the UI layer depends on. GRDB
// implementations live immediately below; `MockRepositories` satisfies the
// same protocols so the UI shell can render against seeded data.

public protocol ContactRepository: Sendable {
    /// Fail-closed read: throws if a single stored row can't be decoded.
    /// `MergeDuplicatesViewModel`'s full-handle-set duplicate detection uses
    /// this and needs it all-or-nothing. `ContactsImporter` and
    /// `ContactsReconciler` don't use this for their existing-ref check —
    /// they read `fetchAllWithDiagnostics()` instead, folding a corrupted
    /// row's `systemContactRef` into their resolved set so it's never
    /// mistaken for new and one bad row can't abort an otherwise-healthy
    /// pass. Callers that need to keep working around one bad row use
    /// `fetchAllWithDiagnostics()` directly (R50).
    func fetchAll() async throws -> [Contact]
    func fetchTracked() async throws -> [Contact]
    func fetch(id: UUID) async throws -> Contact?
    /// Returns every contact whose `contactGroupId` matches `groupId`,
    /// **including archived members** (archival is contact-level, not a
    /// group-membership change — ARCHITECTURE.md §7). Callers that want
    /// active-only members filter on `isActive` themselves.
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact]
    func upsert(_ contact: Contact) async throws
    func archive(id: UUID, at: Date) async throws
    /// Live view of `fetchTracked()`'s result set: yields the current tracked,
    /// active contacts again after any write that could change the set —
    /// never on subscribe (ARCHITECTURE.md §14 PR22 — Overdue/Upcoming's
    /// cadence rows stay current after an action on a different screen).
    /// Scoped to `Contact` reads only: the `ScheduledReminder ⋈ Contact` join
    /// Upcoming's occasion rows need stays on-the-fly until TF-07f (R10).
    /// Never replays the current value on subscribe — the subscriber's own
    /// `fetchTracked()` read is the sole source of initial state; an eager
    /// replay could land after a caller's optimistic update and stomp it
    /// back to stale. Defaults to a stream that finishes immediately, so
    /// read-only fakes don't need an implementation; `GRDBContactRepository`
    /// and `MockContactRepository` override it with a real live stream.
    func observeTracked() async -> AsyncStream<[Contact]>
    /// Field-scoped write for `ContactsReconciler` refresh passes (should-fix,
    /// TF-03 round 7): updates exactly the system-owned columns a reconcile
    /// pass can touch — `displayName`, phone/email arrays,
    /// `preferredChannelValue` when re-derived, and `archivedAt` — and leaves
    /// every other column untouched. `upsert(_:)` does a whole-row overwrite
    /// from a `Contact` value; `ContactsReconciler` builds that from a
    /// snapshot taken at the *start* of a pass, so using `upsert` for a
    /// refresh could silently revert a concurrent user write (e.g. a "mark
    /// caught up" `lastInteractedAt` update) landing on the same row between
    /// snapshot and write. This method can't do that — it never reads the
    /// row it's writing. A no-op if `id` doesn't match a stored row.
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws
    /// Field-scoped write for "Caught up" / "Log other channel…"
    /// (`InteractionLogging.record`) — moves exactly `lastInteractedAt`,
    /// same reason as `updateReconciledFields` above: `InteractionLogging`
    /// builds its write from a `Contact` snapshot fetched at the *start* of
    /// the action, so a whole-row `upsert` could silently clobber a
    /// concurrent `ContactsReconciler` field write on the same row in
    /// between (including un-archiving a contact that pass just archived).
    /// Never reads the row it's writing.
    ///
    /// Returns whether `id` matched a stored row — `false`, not a thrown
    /// error, for the ordinary "no row" case (mirrors `updateReconciledFields`'s
    /// silent no-op). `InteractionLogging.record` uses this to distinguish
    /// "the write landed" from "the contact was archived/deleted between the
    /// earlier fetch and this write" — a caller that ignored the return
    /// value and always reported success would announce "Marked X caught
    /// up" for a write that changed nothing (staged review, same class as
    /// blocker 1's occasion-row false confirmation).
    @discardableResult
    func updateLastInteractedAt(id: UUID, at date: Date) async throws -> Bool
    /// Field-scoped write for the per-contact reminder-window editor (TF-05):
    /// moves exactly `reminderWindowOverride`. Contact Detail holds a `Contact`
    /// snapshot while the editor is open, so a whole-row `upsert` from it
    /// would revert a concurrent reconciler write or a "Caught up"
    /// `lastInteractedAt` write landing in between (§7). The GRDB conformer
    /// never reads the row it's writing: one `UPDATE ... WHERE id = ?`. The
    /// mock reads its in-memory copy and rewrites it in one synchronous step,
    /// so nothing can interleave. The protocol-extension default below, kept
    /// for in-memory test fakes, fetches then upserts.
    ///
    /// Validates `window` first and throws `ReminderWindow.ValidationError`
    /// without writing anything. `nil` clears the override to SQL NULL
    /// ("use the global window"), never the JSON text `"null"` (R39).
    /// Returns `false` when `id` is missing or archived, the same "no match"
    /// rule as `updateLastInteractedAt`.
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool
    /// Field-scoped write for choosing whom to keep in touch with (TF-11's
    /// starter step and its Settings re-entry): moves exactly `tracked` and
    /// `cadenceDays`. The Settings re-entry runs while foreground reconciles
    /// can land, so a whole-row `upsert` from a list snapshot could revert a
    /// reconciled name or a "Caught up" write (§7).
    ///
    /// A `cadenceDays` of 1 or more tracks the contact at that cadence. `nil`
    /// untracks it and clears the cadence, since §7 keeps `cadenceDays` null
    /// whenever `tracked` is false. Zero or less throws
    /// `ContactTrackingError.invalidCadenceDays` without writing anything.
    /// `lastInteractedAt` never moves, so a contact nobody has logged an
    /// interaction with keeps `createdAt` as its anchor (decision #29).
    /// Returns `false` when `id` is missing or archived, the same "no match"
    /// rule as `updateLastInteractedAt`.
    @discardableResult
    func updateTracking(id: UUID, cadenceDays: Int?) async throws -> Bool
    /// Compare-and-set for the default channel change (R58): sets the channel
    /// and value together, only if the channel is still `expected` and the
    /// user didn't choose it. `false` for a missing id, a mismatch or a chosen
    /// channel. Archived rows are written too. Touches no other column.
    @discardableResult
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool
    /// The channel sheet's pick (R58): sets exactly the channel, its value and
    /// `preferredChannelIsChosen`. `false` for a missing or archived id.
    @discardableResult
    func choosePreferredChannel(id: UUID, channel: Channel, value: String, chosen: Bool) async throws -> Bool
    /// Corruption-aware read (R50, `AllContactsViewModel`): every row that
    /// decodes, plus a diagnostic for each row that doesn't. Never mutates,
    /// deletes, or silently skips the corrupt row — it stays exactly as
    /// stored so a later fix (or export) can still reach it.
    ///
    /// Narrower than "any row-content problem": covers
    /// `ContactRecord.toDomain()` decode failures (malformed
    /// `phonesJson`/`emailsJson`, an invalid stored enum/UUID) — the shapes
    /// R50 was written against. A raw SQLite column-type mismatch at the
    /// `FetchableRecord` level still throws through this method uncaught,
    /// same as any other read failure — a schema-level integrity problem
    /// this pass doesn't try to paper over,
    /// not a single row's content (ARCHITECTURE.md §19 R50 scope note).
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport
}

extension ContactRepository {
    public func observeTracked() async -> AsyncStream<[Contact]> {
        // `.bufferingNewest(1)`, not the `.unbounded` default: matches every
        // real conformer's own `observeTracked()` (see
        // `GRDBContactRepository`'s and `MockStore`'s), even though this
        // no-op default finishes immediately and never buffers anything.
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { $0.finish() }
    }
}

/// One stored `Contact` row GRDB fetched but could not decode — malformed
/// JSON in `phonesJson`/`emailsJson`, an invalid stored enum, etc. `rawId` is
/// the raw `id` column value, not necessarily a valid UUID, since corruption
/// can affect any column including the identifier itself.
public struct ContactCorruptionDiagnostic: Sendable, Equatable {
    public let rawId: String
    public let systemContactRef: String
    public let reason: String

    public init(rawId: String, systemContactRef: String, reason: String) {
        self.rawId = rawId
        self.systemContactRef = systemContactRef
        self.reason = reason
    }
}

/// Result of a corruption-aware `Contact` read: healthy rows plus a
/// diagnostic for every row that failed to decode.
public struct ContactFetchReport: Sendable, Equatable {
    public let contacts: [Contact]
    public let corrupted: [ContactCorruptionDiagnostic]

    public init(contacts: [Contact], corrupted: [ContactCorruptionDiagnostic]) {
        self.contacts = contacts
        self.corrupted = corrupted
    }
}

/// The exact column set `ContactRepository.updateReconciledFields` may touch
/// — see that method's doc comment. A struct keeps the call site under the
/// lint parameter-count limit. With `channelChange` set (Edit Contact's
/// save, the reconciler's refresh), `preferredChannelValue` is ignored and the channel columns move
/// only through that compare-and-set (`PreferredChannelChange`).
public struct ReconciledContactFields: Sendable, Equatable {
    public let displayName: String
    public let phoneNumbers: [String]
    public let emailAddresses: [String]
    public let preferredChannelValue: String
    public let archivedAt: Date?
    public let channelChange: PreferredChannelChange?

    public init(
        displayName: String, phoneNumbers: [String], emailAddresses: [String],
        preferredChannelValue: String, archivedAt: Date?, channelChange: PreferredChannelChange? = nil
    ) {
        self.displayName = displayName
        self.phoneNumbers = phoneNumbers
        self.emailAddresses = emailAddresses
        self.preferredChannelValue = preferredChannelValue
        self.archivedAt = archivedAt
        self.channelChange = channelChange
    }
}

/// The one input rule `ContactRepository.updateTracking` enforces on every
/// backend, checked before anything is written.
public enum ContactTrackingError: Error, Equatable {
    /// A cadence of zero or fewer days. Tracking needs at least 1 day; `nil`
    /// is how a caller untracks.
    case invalidCadenceDays(Int)

    static func validate(_ cadenceDays: Int?) throws {
        if let cadenceDays, cadenceDays < 1 { throw invalidCadenceDays(cadenceDays) }
    }
}

public extension ContactRepository {
    /// Default corruption-aware read for backends that never produce an
    /// undecodable row (in-memory fakes and `MockContactRepository`, whose
    /// writes round-trip through `ContactRecord` first): everything
    /// `fetchAll()` returns is healthy. `GRDBContactRepository` overrides
    /// this with a real per-row decode.
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport {
        ContactFetchReport(contacts: try await fetchAll(), corrupted: [])
    }

    /// Fallback for backends that don't need (or, for a plain in-memory
    /// dictionary fake, can't benefit from) a true field-scoped write: fetch,
    /// apply the five fields, upsert. `GRDBContactRepository` and
    /// `MockContactRepository` override this with a write that never reads
    /// the row first.
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws {
        guard var contact = try await fetch(id: id) else { return }
        contact.displayName = fields.displayName
        contact.phoneNumbers = fields.phoneNumbers
        contact.emailAddresses = fields.emailAddresses
        fields.applyChannel(to: &contact)
        contact.archivedAt = fields.archivedAt
        try await upsert(contact)
    }

    /// Fallback mirroring `updateReconciledFields`' own: fetch, move the one
    /// field, upsert. `GRDBContactRepository` and `MockContactRepository`
    /// override this with one write and no fetch-then-upsert.
    ///
    /// Excludes an archived contact the same way as "the row doesn't exist"
    /// (staged review round 8): `InteractionLogging.record()`'s `guard
    /// matched else { throw .notFound }` already exists for exactly this
    /// shape of failure — a contact archived between an earlier fetch and
    /// this write — but until now only a *deleted* contact could produce
    /// `matched == false`; an *archived* one silently succeeded here on
    /// both backends while `ContactDetailViewModel.snooze`'s own
    /// `contact.isActive` guard already rejected the identical race for
    /// Snooze. All three actions now agree.
    @discardableResult
    func updateLastInteractedAt(id: UUID, at date: Date) async throws -> Bool {
        guard var contact = try await fetch(id: id), contact.isActive else { return false }
        contact.lastInteractedAt = date
        try await upsert(contact)
        return true
    }

    /// Same fallback shape as `updateLastInteractedAt` above, for in-memory
    /// test fakes. Validates before the fetch because a fake's `upsert` may
    /// not. `GRDBContactRepository` and `MockContactRepository` override this
    /// with one write and no fetch-then-upsert.
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try window?.validate()
        guard var contact = try await fetch(id: id), contact.isActive else { return false }
        contact.reminderWindowOverride = window
        try await upsert(contact)
        return true
    }

    /// Same fallback shape as `updateReminderWindowOverride` above, for
    /// in-memory test fakes: validates, then fetches and upserts.
    /// `GRDBContactRepository` and `MockContactRepository` override this with
    /// one write and no fetch-then-upsert.
    @discardableResult
    func updateTracking(id: UUID, cadenceDays: Int?) async throws -> Bool {
        try ContactTrackingError.validate(cadenceDays)
        guard var contact = try await fetch(id: id), contact.isActive else { return false }
        contact.tracked = cadenceDays != nil
        contact.cadenceDays = cadenceDays
        try await upsert(contact)
        return true
    }
}

public protocol ContactGroupRepository: Sendable {
    func fetchAll() async throws -> [ContactGroup]
    func fetch(id: UUID) async throws -> ContactGroup?
    func upsert(_ group: ContactGroup) async throws
    /// Deletes the virtual group and clears `contactGroupId` on every member.
    func delete(id: UUID) async throws
}

public protocol ReminderRepository: Sendable {
    /// Pending reminders ordered by `scheduledFor`, then `id`, ascending.
    func fetchAllPending() async throws -> [ScheduledReminder]
    /// The contact's pending reminders ordered by `scheduledFor`, then `id`, ascending.
    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder]
    func upsert(_ reminder: ScheduledReminder) async throws
    func updateState(id: UUID, state: ReminderState) async throws
    /// Compare-and-set: transitions `id`'s state to `to` only if its
    /// *current* state is still `from`, atomically with that check. Returns
    /// whether the transition actually happened.
    ///
    /// The pre-TF-07d caught-up path used to pair a separate `fetchPending`
    /// read with `updateState` to learn whether a pending row existed (staged
    /// review round 7); that left a window between the check and the write
    /// where two concurrent callers could both observe the same
    /// pre-transition state and each believe *it* was the one responsible
    /// for the change (staged review round 8). This method closes that
    /// window by making the check part of the same write.
    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool
    func delete(id: UUID) async throws
    /// Live `ScheduleSnapshot` (R10): the current snapshot on subscribe, then
    /// one per write that changes it; an equal result yields nothing. Its
    /// rows are pending and fired rows plus cancelled occasion rows (R69), so
    /// a reader filters by state. Treat each emission as current state and
    /// never count them: the first may
    /// already hold writes made after subscribing (GRDB starts async, the
    /// mock yields at once). A read error finishes the stream with no value;
    /// TF-07f decides whether the consumer needs the error for a retry
    /// state (R9a). GRDB drops an undecodable contact with its rows, and an
    /// undecodable reminder row, where `fetchPending` throws. SchedulingPass
    /// reads the same snapshot through `fetchSchedule()`, and its orphan sweep
    /// leaves an undecodable contact's rows alone. The mock can't fail to
    /// decode, so parity covers healthy rows only. No default: a missing
    /// implementation must fail to compile.
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot>
    /// One read of the snapshot `observeSchedule()` emits first, with the same
    /// rows, order and decode tolerance, but no subscription. SchedulingPass
    /// reads this while it holds its lock, so GRDB reads it off the main queue
    /// (R66). Throws where the observation would finish without a value, such
    /// as a missing window row. No default: a missing implementation must fail
    /// to compile.
    func fetchSchedule() async throws -> ScheduleSnapshot
}

public protocol InteractionRepository: Sendable {
    /// The contact's logs ordered by `occurredAt` descending, then `id` ascending.
    func fetchRecent(forContact contactId: UUID, limit: Int) async throws -> [InteractionLog]
    func append(_ log: InteractionLog) async throws
}

public protocol ReminderWindowRepository: Sendable {
    func fetchGlobal() async throws -> ReminderWindow
    /// Validates the window before replacing the persisted singleton.
    func saveGlobal(_ window: ReminderWindow) async throws
}

public protocol UserProfileRepository: Sendable {
    func fetch() async throws -> UserProfile
    func save(_ profile: UserProfile) async throws
}

// MARK: - GRDB implementations

/// Bag-of-repositories backed by a single GRDB `DatabaseQueue`. Production
/// owns one instance; tests swap in `MockRepositories` at the protocol seam.
public struct GRDBRepositories: Sendable {
    private let dbQueue: DatabaseQueue

    public init(dbQueue: DatabaseQueue) {
        self.dbQueue = dbQueue
    }

    public var contacts: any ContactRepository { GRDBContactRepository(dbQueue: dbQueue) }
    public var groups: any ContactGroupRepository { GRDBContactGroupRepository(dbQueue: dbQueue) }
    public var reminders: any ReminderRepository { GRDBReminderRepository(dbQueue: dbQueue) }
    public var interactions: any InteractionRepository { GRDBInteractionRepository(dbQueue: dbQueue) }
    public var window: any ReminderWindowRepository { GRDBReminderWindowRepository(dbQueue: dbQueue) }
    public var profile: any UserProfileRepository { GRDBUserProfileRepository(dbQueue: dbQueue) }
}

struct GRDBContactRepository: ContactRepository {
    let dbQueue: DatabaseQueue

    func fetchAll() async throws -> [Contact] {
        try await dbQueue.read { db in
            try ContactRecord.fetchAll(db).map { try $0.toDomain() }
        }
    }

    func fetchTracked() async throws -> [Contact] {
        try await dbQueue.read { db in
            try ContactRecord
                .filter(Column("tracked") == true && Column("archivedAt") == nil)
                .fetchAll(db)
                .map { try $0.toDomain() }
        }
    }

    func fetch(id: UUID) async throws -> Contact? {
        try await dbQueue.read { db in
            try ContactRecord.fetchOne(db, key: id.uuidString).map { try $0.toDomain() }
        }
    }

    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        try await dbQueue.read { db in
            try ContactRecord
                .filter(Column("contactGroupId") == groupId.uuidString)
                .fetchAll(db)
                .map { try $0.toDomain() }
        }
    }

    func upsert(_ contact: Contact) async throws {
        let record = try ContactRecord(from: contact)
        try await dbQueue.write { db in
            try record.save(db)
        }
    }

    /// Stamps `archivedAt` as integer epoch seconds, dropping sub-second
    /// precision silently — every Date column stores this way (`Records.swift`, ARCHITECTURE.md §7).
    func archive(id: UUID, at: Date) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE Contact SET archivedAt = ? WHERE id = ?",
                arguments: [Int(at.timeIntervalSince1970), id.uuidString])
        }
    }

    func observeTracked() async -> AsyncStream<[Contact]> {
        let observation = ValueObservation.tracking { db in
            try ContactRecord
                .filter(Column("tracked") == true && Column("archivedAt") == nil)
                .fetchAll(db)
        }
        // `.bufferingNewest(1)`, not the `.unbounded` default: TF-03's
        // `ContactsReconciler` broadcasts once per changed contact through
        // `upsertContact`/`updateReconciledFields`, so an N-contact
        // reconciliation pass would otherwise queue N full `fetchTracked()`
        // reloads per subscribed screen — this collapses that burst to the
        // single latest snapshot, which is all any subscriber ever needs
        // (`observeTracked()`'s own contract is "the current tracked set,"
        // not "every intermediate state along the way").
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // `ValueObservation.start` always fires once immediately with the
            // current value — that first call is the replay the protocol doc
            // says never to send; only a later change reaches `continuation`.
            // An earlier version tried `observation.values(in: dbQueue)
            // .dropFirst()` to avoid this hand-rolled flag; it hung
            // indefinitely in the contract-test suite (both backends) for
            // reasons not further investigated. Reverted to this proven form.
            var isInitialValue = true
            // `onTermination` assigned *before* `start(...)` runs, not
            // after: a synchronous `onError` inside `start(...)` triggers it
            // before a cancellable exists to cancel. See `CancellableBox`
            // for how `set`/`cancel` stay safe regardless of which runs
            // first.
            let box = CancellableBox()
            continuation.onTermination = { _ in box.cancel() }
            let cancellable = observation.start(
                in: dbQueue,
                onError: { _ in
                    // Ends the live stream; the screen keeps its last-known
                    // rows rather than crash, matching every other read
                    // path's fail-visible-not-fail-crash posture.
                    continuation.finish()
                },
                onChange: { records in
                    if isInitialValue {
                        isInitialValue = false
                        return
                    }
                    // `compactMap`, not `(try? records.map { ... }) ?? []`:
                    // the earlier form let one undecodable row collapse the
                    // *entire* emission to empty — Overdue would render "all
                    // caught up" while every other contact the user still
                    // owes is just as real, silently misreporting their
                    // relationships. `compactMap` drops only the row that
                    // fails, matching `fetchAllWithDiagnostics()`'s R50
                    // per-row tolerance on the ordinary read path — this is
                    // that same tolerance applied to the live-observation
                    // path, which R50 didn't originally reach.
                    continuation.yield(records.compactMap { try? $0.toDomain() })
                }
            )
            box.set(cancellable)
        }
    }

    func fetchAllWithDiagnostics() async throws -> ContactFetchReport {
        try await dbQueue.read { db in
            let records = try ContactRecord.fetchAll(db)
            var healthy: [Contact] = []
            var corrupted: [ContactCorruptionDiagnostic] = []
            healthy.reserveCapacity(records.count)
            for record in records {
                do {
                    healthy.append(try record.toDomain())
                } catch {
                    corrupted.append(ContactCorruptionDiagnostic(
                        rawId: record.id,
                        systemContactRef: record.systemContactRef,
                        reason: String(describing: error)
                    ))
                }
            }
            return ContactFetchReport(contacts: healthy, corrupted: corrupted)
        }
    }
}
