import Foundation

/// The sole writer of `ScheduledReminder` rows (§9a, decision #36).
/// `runFull()` and `run(for:)` derive every pending row from the contacts,
/// the global window, per-contact overrides and the injected occasions;
/// Snooze, `recordInteraction` and `regroup` write through the same lock.
///
/// **Virtual merges (§7, TF-10).** A group with a face is one target: the face (its primary)
/// gets the cadence row, anchored on the group's latest `lastInteractedAt` (`ContactGrouping.anchor`),
/// and every occasion row of its family; an absorbed card gets none. `run(for:)` covers the card's
/// whole group. A group change moves a target's anchor, earlier or later, with no
/// interaction; `regroup`'s cycle carry keeps a fired cycle from notifying again.
///
/// **Derivation (§9).** A cadence row's `scheduledFor` is `nextAllowedSlot(max(now, overdueAt, snoozedUntil))`
/// in the contact's effective window (`reminderWindowOverride ?? global`), moved past the day of any occasion
/// of the same contact that will notify (contract 6). An occasion row's `scheduledFor` is its next occurrence
/// at the global `occasionTime`, moved out of the effective window's quiet hours by
/// `ReminderEngine.occasionFireDate`, or the occurrence itself when quiet hours run past its day (§9 contract
/// 4: the row stays, no notification).
///
/// **Per-pass window (R55).** Every run reads the global window and builds its calendar from that window's
/// timezone. Nothing is cached, so a window edit never leaves the pass on a stale zone or needs a second pass.
///
/// **Fired marking and no re-nag (§9 "Notification fired").** Each run first marks covered pending rows at
/// or before `now` fired. The pass never cancels a fired row; Snooze replaces a fired cadence row with a
/// pending one in the same cycle (§9 Snooze). Each row records its cycle in `firedCycle` (§7 v4). A fired
/// cadence row stays while that cycle covers `overdueAt`. Only an interaction, or a longer cadence whose
/// overdue time is still ahead at the first run after the edit, starts a new cycle. A fired occasion holds
/// every occurrence up to its day, and a cancelled occasion row keeps that hold (the snapshot carries it,
/// R69). A clock set back re-arms neither, with 1 exception (§9): a cadence lengthened, then the clock set
/// back before its new overdue time with no run in between.
///
/// **Corrupt rows.** Runs read one `fetchSchedule()` snapshot, which drops an undecodable contact (with its
/// rows) or row. The pass never cancels what it can't decode, one bad row never stops scheduling for everyone
/// else, and a write at an undecodable row's id replaces it. The orphan sweep's reads fail closed and skip
/// only the sweep: `runFull()` over any undecodable pending row, `run(for:)` only over that contact's.
///
/// **OS notifications (§9a).** The pass is the only caller of the scheduling members. After every run and
/// every Snooze it syncs the OS pending list to the rows (`SchedulingPass+Notifications.swift`); nil
/// `notifications` means no OS calls.
public actor SchedulingPass {
    // Internal, not private, so the notification sync in its own file reads them.
    let reminders: any ReminderRepository
    private let contacts: any ContactRepository
    private let interactions: any InteractionRepository
    private let window: any ReminderWindowRepository
    let occasions: @Sendable ([Contact]) async -> [ContactOccasion]
    /// Awaited outside the lock before each entry that reads occasions (`lockAfterLoadingOccasions`).
    let loadOccasions: @Sendable () async -> Void
    let unknownOccasionSources: @Sendable () async -> Set<OccasionSource>
    let notifications: (any NotificationScheduling)?
    let clock: @Sendable () -> Date

    /// Cadence-eligible contacts whose effective window has zero capacity, as of the last run that
    /// covered them (§9 contract 2, R4). They get no cadence row; occasion rows ignore capacity
    /// (contract 4). Contact Detail shows the badge from this (TF-07g). A run sets each contact's entry
    /// when it checks that contact, so a run that throws leaves each contact it did not reach at its last answer.
    public private(set) var zeroCapacityContactIds: Set<UUID> = []

    /// One FIFO lock over every mutation (R59). Each mutation suspends between its reads and its writes, and an
    /// actor is reentrant at every suspension; the lock keeps a decision made before a suspension from being
    /// applied after someone else's write.
    ///
    /// **Load-bearing premise: one instance.** The lock is actor state, so it serialises only callers sharing
    /// this `SchedulingPass`. `AppRuntime` holds exactly one and every screen gets that one.
    private var isBusy = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []

    /// Suspends until no other mutation is in flight. Always pair with `unlock` via `defer`.
    func lock() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { lockWaiters.append($0) }
        // `unlock` hands the lock over without releasing it, so it is held for us and no third caller slips in.
    }

    func unlock() {
        guard !lockWaiters.isEmpty else {
            isBusy = false
            return
        }
        lockWaiters.removeFirst().resume()
    }

    /// The lock for every entry that reads occasions. The source's first read lands before the lock is taken,
    /// so no Contacts or Calendar read ever runs inside it (R66); inside, `occasions` reads the cache.
    func lockAfterLoadingOccasions() async {
        await loadOccasions()
        await lock()
    }

    /// `interactions`, `window` and `occasions` have no default: a silent fallback is the R9 bug. Production
    /// passes the `OccasionStore` cache (Contacts and Calendar), or `[]` without a store, and the store's
    /// `loadIfNeeded` and `unknownSources`. `notifications` nil means the pass makes no OS calls at all.
    public init(
        reminders: any ReminderRepository,
        contacts: any ContactRepository,
        interactions: any InteractionRepository,
        window: any ReminderWindowRepository,
        occasions: @escaping @Sendable ([Contact]) async -> [ContactOccasion],
        loadOccasions: @escaping @Sendable () async -> Void = {},
        unknownOccasionSources: @escaping @Sendable () async -> Set<OccasionSource> = { [] },
        notifications: (any NotificationScheduling)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reminders = reminders
        self.contacts = contacts
        self.interactions = interactions
        self.window = window
        self.occasions = occasions
        self.loadOccasions = loadOccasions
        self.unknownOccasionSources = unknownOccasionSources
        self.notifications = notifications
        self.clock = clock
    }

    // MARK: - Runs

    /// Launch, foreground, and global-window reconcile (§9a). Idempotent: a
    /// second run on the same clock makes no writes.
    public func runFull() async throws {
        await lockAfterLoadingOccasions()
        defer { unlock() }
        try await reschedule(only: nil)
    }

    /// One contact's reconcile, after an override edit.
    public func run(for contactId: UUID) async throws {
        await lockAfterLoadingOccasions()
        defer { unlock() }
        try await reschedule(only: contactId)
    }

    /// One `now` for the whole run: the rows are derived with it and every OS call of the sync uses it.
    /// The sync runs when the derivation throws too, so a row written fired before the throw is delivered.
    func reschedule(only contactId: UUID?) async throws {
        let now = clock()
        var delivering: [ScheduledReminder] = []
        do {
            try await deriveRows(only: contactId, now: now, delivering: &delivering)
        } catch {
            await syncNotifications(now: now, delivering: delivering)
            throw error
        }
        await syncNotifications(now: now, delivering: delivering)
    }

    /// A contact this run covers: every tracked, active contact in the snapshot, or only those in `contactId`'s
    /// group family (`ContactGrouping.family`). Marks its due pending rows fired, writes its rows, and cancels
    /// pending rows it shouldn't have, except held occasion rows (`heldOccasionKinds`), which it leaves alone.
    /// `delivering` collects each row this call wrote fired as a new delivery (`isNewDelivery`).
    private func deriveRows(only contactId: UUID?, now: Date, delivering: inout [ScheduledReminder]) async throws {
        // One read holds the contacts, the pending and fired rows, and the window. A one-shot fetch, never
        // the observation: GRDB delivers that on the main queue, and this await holds the lock (R66).
        let snapshot = try await reminders.fetchSchedule()
        let context = Context(now: now, global: snapshot.window)
        let (global, calendar) = (context.global, context.calendar)
        let grouping = snapshot.grouping
        let scope = contactId.map { Set(grouping.family(of: $0)) }
        let targets = snapshot.contacts.filter { scope?.contains($0.id) ?? true }
        let targetIds = Set(targets.map(\.id))
        // §9 "Notification fired": a due covered pending row counts as delivered and is marked fired, and a
        // due row this call writes is written fired, so after a run returns no covered pending row is due, a held one aside.
        // Marking changes only `state`. A cadence row keeps the cycle its writer stored, and the hold below
        // stamps a new one; a fired occasion row's own `scheduledFor` becomes its latest fire time (`lastFired`).
        let (allOccasions, held) = await occasionsAndHeldKinds(for: targets, grouping: grouping)
        var rows = snapshot.reminders
        for (index, row) in rows.enumerated() where row.state == .pending && row.scheduledFor <= now
            && targetIds.contains(row.contactId) && !Self.isHeld(row, held) {
            guard try await reminders.transitionState(id: row.id, from: .pending, to: .fired) else { continue }
            rows[index].state = .fired
        }
        let existingById = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var desiredIds = Set<UUID>()
        var zeroCapacity = Set<UUID>()
        for contact in targets {
            let effective = contact.reminderWindowOverride ?? global
            let occurrences = Self.nearestOccurrences(
                of: Self.occasions(of: contact, from: allOccasions, grouping: grouping)
                    .filter { held[contact.id]?.contains($0.kind) != true },
                context: context
            )
            for (occasion, occurrence) in occurrences {
                let id = Self.reminderID(contactId: contact.id, kind: occasion.kind)
                desiredIds.insert(id)
                // The fire time of the latest fired occurrence: a fired row's own `scheduledFor` (marking fires a
                // due row), else the time a pending row carries forward on every rewrite. An occurrence on or
                // before that day is held, so a "fire now" occurrence can't chase the clock and a clock set back,
                // even by a year, can't re-arm it.
                let existing = existingById[id]
                let lastFired = existing.flatMap { $0.state == .fired ? $0.scheduledFor : $0.firedCycle }
                if let lastFired,
                   calendar.compare(occurrence, to: lastFired, toGranularity: .day) != .orderedDescending {
                    continue
                }
                let fireDate = context.engine.occasionFireDate(
                    for: occurrence,
                    in: effective,
                    timeZone: calendar.timeZone
                )
                var desired = ScheduledReminder(
                    id: id,
                    contactId: contact.id,
                    kind: occasion.kind,
                    occasionDate: occasion.monthDay.isoString,
                    occasionLabel: occasion.label,
                    scheduledFor: fireDate ?? occurrence,
                    osNotificationId: Self.notificationId(contactId: contact.id, kind: occasion.kind),
                    firedCycle: lastFired
                )
                if desired.scheduledFor <= now { desired.state = .fired }
                if existing != desired {
                    try await reminders.upsert(desired)
                    // A row that never notifies (quiet hours past its day) is written fired but delivers nothing.
                    if fireDate != nil && Self.isNewDelivery(desired, existing: existing) { delivering.append(desired) }
                }
            }

            // An absorbed card's pending row is cancelled below; its fired row stays as history.
            guard contact.isCadenceEligible, !grouping.isAbsorbed(contact.id),
                  let cadenceDays = contact.cadenceDays else {
                zeroCapacityContactIds.remove(contact.id)
                continue
            }
            let id = Self.reminderID(contactId: contact.id, kind: .cadence)
            let existing = existingById[id]
            let anchor = grouping.anchor(of: contact)
            let overdueAt = anchor.addingTimeInterval(TimeInterval(cadenceDays) * 86_400)
            // The floor governs only while its slot is still ahead; once that slot has started the snooze is spent.
            let floor = existing.flatMap { $0.state == .pending && $0.scheduledFor > now ? $0.snoozedUntil : nil }
            // Capacity first: zero capacity records the contact; the cancel loop cancels a future row.
            guard let slot = Self.cadenceSlot(
                overdueAt: overdueAt,
                floor: floor,
                window: effective,
                occurrences: occurrences.map(\.1) + Self.heldDays(of: contact.id, in: rows, held: held),
                context: context
            ) else {
                // The covered-row cancel loop below cancels a future pending row, floor and all
                // (a due one was marked fired at the top), so a snooze doesn't survive a capacity
                // loss. Accepted: the editors refuse to save a zero-capacity window (§9 contract 2).
                zeroCapacity.insert(contact.id)
                zeroCapacityContactIds.insert(contact.id)
                continue
            }
            zeroCapacityContactIds.remove(contact.id)
            desiredIds.insert(id)
            // No re-nag: keep a fired row whose stored cycle covers overdueAt, so a clock set back can't re-arm
            // it. `>=` also holds a shorter cadence, by the invariant in `recordInteraction`. Otherwise, once
            // overdue, keep a fired row slotted at or after the anchor and store the new cycle on it: a longer
            // cadence that is already overdue, or a row with no cycle (written before v4). The first run that
            // sees it reads the clock for that answer, and later runs keep the stored one.
            // A stored cycle after the anchor was derived from this anchor (anchor plus the old cadence), so
            // the row is this cycle's even when its slot starts before the anchor (a 1-day cadence on a 25-hour
            // day). An old cycle's stored value is at or before the anchor. Rows with no cycle use the slot.
            if let existing, existing.state == .fired {
                if let cycle = existing.firedCycle, cycle >= overdueAt { continue }
                if overdueAt <= now && existing.firedCycle.map({ anchor < $0 }) ?? (anchor <= existing.scheduledFor) {
                    var stamped = existing
                    stamped.firedCycle = overdueAt
                    try await reminders.upsert(stamped)
                    continue
                }
            }
            // A pending row written before v4 has no cycle, so the first run after v4 rewrites it once, with
            // the same slot, state and floor.
            let desired = ScheduledReminder(
                id: id,
                contactId: contact.id,
                kind: .cadence,
                scheduledFor: slot,
                osNotificationId: Self.notificationId(contactId: contact.id, kind: .cadence),
                state: slot <= now ? .fired : .pending,
                snoozedUntil: floor,
                firedCycle: overdueAt
            )
            if existing != desired {
                try await reminders.upsert(desired)
                if Self.isNewDelivery(desired, existing: existing) { delivering.append(desired) }
            }
        }

        // Pending rows of covered contacts that no longer belong: a cadence
        // that went away, a zero-capacity window, an occasion that's gone, a
        // non-canonical id. Fired rows are history and stay.
        for row in rows where row.state == .pending && targetIds.contains(row.contactId)
            && !desiredIds.contains(row.id) && !Self.isHeld(row, held) {
            try await reminders.transitionState(id: row.id, from: .pending, to: .cancelled)
        }
        try await sweepOrphans(snapshotContactIds: Set(snapshot.contacts.map(\.id)), only: contactId, now: now)

        if let scope {
            // `family(of:)` always holds `contactId`, so a contact the snapshot lacks is cleared too.
            zeroCapacityContactIds.subtract(scope)
            zeroCapacityContactIds.formUnion(zeroCapacity)
        } else {
            zeroCapacityContactIds = zeroCapacity
        }
    }

    /// Retires pending rows whose contact the snapshot doesn't hold (untracked or archived, so the
    /// snapshot can't show them). A due row is treated as delivered, so it becomes fired history and a
    /// returning contact keeps the no-re-nag hold (§9 "Notification fired"); a future row is cancelled.
    private func sweepOrphans(snapshotContactIds: Set<UUID>, only contactId: UUID?, now: Date) async throws {
        if let contactId, snapshotContactIds.contains(contactId) { return }
        let pending: [ScheduledReminder]
        do {
            if let contactId {
                pending = try await reminders.fetchPending(forContact: contactId)
            } else {
                pending = try await reminders.fetchAllPending()
            }
        } catch {
            // The fail-closed read failed (an undecodable row, or any other read error), so orphans stay
            // pending. An undecodable pending row fails this read in every `runFull()`, and in `run(for:)`
            // for its own contact outside the snapshot (SQL filters by contact). The screens read the snapshot,
            // which drops only that row (TF-07f). The type only: an error can carry row or contact values.
            let errorType = String(describing: type(of: error))
            Self.log.error("orphan sweep skipped: \(errorType, privacy: .public)")
            return
        }
        for row in pending where !snapshotContactIds.contains(row.contactId) {
            // Only a contact that decodes as untracked or archived has its rows retired. `try?` leaves the row
            // alone for a contact that fails to decode (the snapshot's policy) or a failed read (the next
            // run retries). A contact tracked since the snapshot is the next run's to schedule.
            guard let contact = try? await contacts.fetch(id: row.contactId),
                  !(contact.tracked && contact.isActive) else { continue }
            let retired: ReminderState = row.scheduledFor <= now ? .fired : .cancelled
            try await reminders.transitionState(id: row.id, from: .pending, to: retired)
        }
    }

    // MARK: - Snooze and caught up

    /// Snooze 1 week (decision #31, owner ruling 1) on the card's group face (TF-10), with
    /// the group anchor, so a member's Snooze snoozes the group row. The floor is the tap time
    /// plus 7 calendar days in the global window's timezone, and
    /// `scheduledFor` is that floor resolved into the contact's effective
    /// window by the same derivation `runFull()` uses, so the next run
    /// rewrites nothing (R57's write half). State stays `.pending`; no
    /// interaction is logged and `lastInteractedAt` never moves.
    ///
    /// Calendar days, not `7 * 86_400` seconds: elapsed time crosses a DST
    /// transition at a different wall-clock time (§9 contract 1). Repeating a
    /// snooze replaces the floor with one week from this tap.
    ///
    /// Returns `false` without writing for a contact that isn't
    /// `isCadenceEligible` (R54: checked here because a caller can act on a
    /// stale contact), a failed contact read, or a zero-capacity window.
    /// Throws when the window read or the write fails.
    @discardableResult
    public func snooze(contactId: UUID) async throws -> Bool {
        await lockAfterLoadingOccasions()
        defer { unlock() }
        // `try?` twice. A failed snapshot read falls back to the card alone, as if ungrouped; a
        // wrong id's row is cancelled by the next run. A failed contact read refuses like an
        // ineligible contact, and the caller learns it from the `false` return.
        let grouping = try? await reminders.fetchSchedule().grouping
        let target = grouping?.faceId(of: contactId) ?? contactId
        guard let contact = try? await contacts.fetch(id: target), contact.isCadenceEligible,
              let cadenceDays = contact.cadenceDays else { return false }
        let global = try await window.fetchGlobal()
        let context = Context(now: clock(), global: global)
        let now = context.now
        let week = context.calendar.date(byAdding: .day, value: 7, to: now) ?? now.addingTimeInterval(7 * 86_400)
        // Whole seconds, as the row stores it, so the next run resolves the
        // stored floor to the same slot this write does.
        let floor = Date(timeIntervalSince1970: week.timeIntervalSince1970.rounded(.down))
        let cards = Self.occasionCards(for: [contact], grouping: grouping)
        let occurrences = Self.nearestOccurrences(
            of: Self.occasions(of: contact, from: await occasions(cards), grouping: grouping), context: context
        )
        let anchor = grouping?.anchor(of: contact) ?? contact.lastInteractedAt ?? contact.createdAt
        let overdueAt = anchor.addingTimeInterval(TimeInterval(cadenceDays) * 86_400)
        guard let slot = Self.cadenceSlot(
            overdueAt: overdueAt,
            floor: floor,
            window: contact.reminderWindowOverride ?? global,
            occurrences: occurrences.map(\.1),
            context: context
        ) else {
            return false
        }
        try await reminders.upsert(ScheduledReminder(
            id: Self.reminderID(contactId: target, kind: .cadence),
            contactId: target,
            kind: .cadence,
            scheduledFor: slot,
            osNotificationId: Self.notificationId(contactId: target, kind: .cadence),
            state: .pending,
            snoozedUntil: floor,
            // The run stores this too, so it doesn't rewrite a snoozed row.
            firedCycle: overdueAt
        ))
        // The old request (or a digest naming this contact) is replaced before Snooze returns.
        await syncNotifications(now: now, delivering: [])
        return true
    }

    /// Caught up and Log other (§9 re-evaluation triggers, R60) in one lock
    /// span. For a grouped card, the row and the reschedule are its group
    /// face's and the log is the card's own (TF-10, MUST 2):
    /// `.pending` or `.fired` to `.userCaughtUp` on the cadence row (a
    /// compare-and-set, never an insert, R59), log through
    /// `InteractionLogging`, then `reschedule(only:)`, never `run(for:)`,
    /// which would wait on this lock. The transition comes first so every
    /// `lastInteractedAt` broadcast lands after the snooze is gone.
    ///
    /// If logging throws, a row this call cleared goes back to the state it
    /// left, floor included; the lock keeps anything else from moving it first.
    /// Then it returns `false` for a notification whose contact isn't
    /// `isCadenceEligible` (a notification can outlive tracking) and
    /// rethrows anything else. A failed reschedule after a logged interaction
    /// still returns `true`. It may have written the pending replacement
    /// before a later cancellation threw; the next run finishes the job.
    @discardableResult
    public func recordInteraction(contactId: UUID, _ interaction: Interaction) async throws -> Bool {
        await lockAfterLoadingOccasions()
        defer { unlock() }
        // `try?`: a failed read falls back to the card itself, and the reschedule then fails as it would have.
        let target = (try? await reminders.fetchSchedule().grouping.faceId(of: contactId)) ?? contactId
        let cadenceId = Self.reminderID(contactId: target, kind: .cadence)
        // Invariant: only this span moves `lastInteractedAt`, after clearing the row, so every fired cadence row was
        // derived after that move (its slot can precede it on a 25-hour day). The hold never keeps an answered row.
        // So a fired row's `firedCycle` and the current `overdueAt` share an anchor and differ only by a cadence
        // edit. The hold's `firedCycle >= overdueAt` relies on this to cover a shorter cadence. A group change
        // (`regroup`) moves a target's anchor with no interaction, earlier or later. The hold alone can't tell
        // that cycle's rows apart; `regroup`'s cycle carry is what keeps a fired cycle from notifying again.
        var clearedFrom: ReminderState?
        if try await reminders.transitionState(id: cadenceId, from: .pending, to: .userCaughtUp) {
            clearedFrom = .pending
        } else if try await reminders.transitionState(id: cadenceId, from: .fired, to: .userCaughtUp) {
            clearedFrom = .fired
        }
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)
        do {
            switch interaction {
            case .caughtUp:
                try await logging.markCaughtUp(contactId: contactId, at: clock())
            case .caughtUpFromNotification:
                try await logging.markCaughtUp(contactId: contactId, at: clock(), requireCadenceEligible: true)
            case .other(let channel):
                try await logging.logOther(contactId: contactId, channel: channel, at: clock())
            case .opened(let channel):
                try await logging.logOther(contactId: contactId, channel: channel, at: clock(), source: .reminderTap)
            }
        } catch {
            if let clearedFrom {
                do {
                    try await reminders.transitionState(id: cadenceId, from: .userCaughtUp, to: clearedFrom)
                } catch {
                    let errorType = String(describing: type(of: error))
                    Self.log.error("couldn't restore a cleared cadence row: \(errorType, privacy: .public)")
                }
            }
            if error is InteractionLogging.NotCadenceEligible { return false }
            throw error
        }
        do {
            try await reschedule(only: target)
        } catch {
            let errorType = String(describing: type(of: error))
            Self.log.error("reschedule after an interaction failed: \(errorType, privacy: .public)")
        }
        return true
    }
}

// MARK: - Identity

// An extension only to keep the actor body under `type_body_length`.
extension SchedulingPass {
    static func notificationId(contactId: UUID, kind: ReminderKind) -> String {
        "contact-\(contactId.uuidString)-\(kind.rawValue)"
    }

    /// A contact's row of one kind always lives at this id, so writers race
    /// one primary key instead of inserting duplicates (R54/R59): the UUID's
    /// bytes XORed with a 16-byte salt from the kind, deterministic across
    /// launches (unlike `Hasher`) and distinct per kind. The cadence salt is
    /// "cadence-reminder", the TF-04 derivation, so existing rows keep their
    /// ids. `uuid_t` is 16 bytes, so the indexing can't go out of bounds.
    static func reminderID(contactId: UUID, kind: ReminderKind) -> UUID {
        let salt = Array("\(kind.rawValue)-reminder".utf8.prefix(16))
        var bytes = withUnsafeBytes(of: contactId.uuid) { Array($0) }
        for index in bytes.indices {
            bytes[index] ^= salt[index % salt.count]
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // Internal so the notification sync in its own file logs under the same category.
    static let log = RegardsLogger.feature("SchedulingPass")
}
