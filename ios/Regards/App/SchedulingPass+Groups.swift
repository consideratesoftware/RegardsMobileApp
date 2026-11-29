import Foundation

// Virtual merges (§7 "Scheduling under virtual merges", §9a, TF-10). In its own
// file to keep SchedulingPass.swift under `file_length`. It calls the lock and
// `reschedule(only:)`, which are internal for this reason.
extension SchedulingPass {
    /// Merge, link and unmerge, in one lock span: read the schedule, run `change`
    /// (the group write), read it again, carry cycles (`carryCycles`), then
    /// reschedule every contact. A throw from the first read or from `change`
    /// rethrows with nothing else written. A throw after the group write landed
    /// rethrows too, and the next `runFull()` repairs the rows.
    ///
    /// Invariant: after `regroup` returns, no card or group is notified again for
    /// a cycle that already fired after its last interaction, and a snooze the
    /// group or a card had survives the change (§9a).
    public func regroup(_ change: @Sendable () async throws -> Void) async throws {
        await lockAfterLoadingOccasions()
        defer { unlock() }
        let before = try await reminders.fetchSchedule()
        try await change()
        let after = try await reminders.fetchSchedule()
        try await carryCycles(before: before, after: after, now: clock())
        try await reschedule(only: nil)
    }

    /// The cycle carry for a Contacts reconcile, from a snapshot read before it. A reconcile can
    /// archive or unarchive a grouped card, which hands its group's face to another card
    /// (`ContactGrouping`) with no `regroup`. Without the carry, the new face's cancelled row would
    /// notify again for a cycle the old face already fired, and a snooze would be lost. It writes
    /// no delivery; the caller's `runFull()` reschedules after it. `before` was read without the
    /// lock, so a row written since then is taken from the fresh read (`after` wins).
    public func carryCycles(since before: ScheduleSnapshot) async throws {
        await lock()
        defer { unlock() }
        let after = try await reminders.fetchSchedule()
        try await carryCycles(before: before, after: after, now: clock())
    }

    /// Face, family and anchor answers for Contact Detail, from one snapshot.
    /// A read only, so it takes no lock, like `nextReminderDate`.
    public func currentGrouping() async throws -> ContactGrouping {
        try await reminders.fetchSchedule().grouping
    }

    /// The cycle carry. A group change moves a target's anchor with no
    /// interaction, earlier or later, so the hold alone can't tell whether the
    /// target's new cycle already fired. For each cadence target T in `after`
    /// whose family changed, unless T's own row has a snooze still ahead or is
    /// a fired cycle covering T's `overdueAt`, it reads the cadence rows of T's
    /// families before and after:
    /// - a row pending with a snooze still ahead: T's row is written pending
    ///   with the latest such floor, so the snooze survives (the reschedule
    ///   resolves the slot in T's window, never before the floor);
    /// - else, once T is overdue, a row fired at or after T's anchor: T's row is
    ///   written fired at that `scheduledFor` with `firedCycle = overdueAt`, so
    ///   the hold keeps it.
    ///
    /// A pending row at or before `now` counts as fired at its `scheduledFor`:
    /// iOS delivered it at its slot, and only the next run marks it. Neither
    /// write delivers anything.
    ///
    /// The occasion carry: a face is reminded of its family's occasions
    /// (`occasions(of:from:grouping:)`), so a group change can hand a target
    /// an occurrence another card already fired. For each target T in `after`
    /// that isn't absorbed and whose family changed, and each occasion kind,
    /// the latest fire time among that kind's rows of T's old and new families
    /// (a fired or due row's `scheduledFor`, else its `firedCycle`). When its
    /// local day is later than T's own row's, and T's own row isn't due, T's
    /// row is written fired at that time, with T's own fire time as its
    /// `firedCycle`, so the hold keeps that occurrence. It delivers nothing.
    /// A held kind's pending row (`heldOccasionKinds`) keeps its slot and request: only its `firedCycle` moves
    /// to that time, so a failed read loses no reminder and the next good run still holds that occurrence.
    func carryCycles(before: ScheduleSnapshot, after: ScheduleSnapshot, now: Date) async throws {
        let (old, new) = (before.grouping, after.grouping)
        // The group write touches no reminder row, so a row in both reads is the same; `after` wins.
        let rows = Dictionary(
            (before.reminders + after.reminders).map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        func hasFired(_ row: ScheduledReminder) -> Bool {
            row.state == .fired || (row.state == .pending && row.scheduledFor <= now)
        }
        func hasLiveFloor(_ row: ScheduledReminder) -> Bool {
            row.state == .pending && row.scheduledFor > now && row.snoozedUntil != nil
        }
        for contact in after.contacts where contact.isCadenceEligible && !new.isAbsorbed(contact.id) {
            guard let cadenceDays = contact.cadenceDays else { continue }
            let (oldFamily, newFamily) = (Set(old.family(of: contact.id)), Set(new.family(of: contact.id)))
            guard oldFamily != newFamily else { continue }
            let id = Self.reminderID(contactId: contact.id, kind: .cadence)
            let anchor = new.anchor(of: contact)
            let overdueAt = anchor.addingTimeInterval(TimeInterval(cadenceDays) * 86_400)
            let own = rows[id]
            if let own, hasLiveFloor(own) { continue }
            if let own, hasFired(own), let cycle = own.firedCycle, cycle >= overdueAt { continue }
            let family = oldFamily.union(newFamily).compactMap { rows[Self.reminderID(contactId: $0, kind: .cadence)] }
            let snoozed = family.filter(hasLiveFloor)
                .max { ($0.snoozedUntil ?? .distantPast) < ($1.snoozedUntil ?? .distantPast) }
            let fired = family.filter { hasFired($0) && $0.scheduledFor >= anchor }
                .max { $0.scheduledFor < $1.scheduledFor }
            let desired: ScheduledReminder
            if let snoozed {
                desired = ScheduledReminder(
                    id: id, contactId: contact.id, kind: .cadence, scheduledFor: snoozed.scheduledFor,
                    osNotificationId: Self.notificationId(contactId: contact.id, kind: .cadence),
                    state: .pending, snoozedUntil: snoozed.snoozedUntil, firedCycle: overdueAt
                )
            } else if overdueAt <= now, let fired {
                desired = ScheduledReminder(
                    id: id, contactId: contact.id, kind: .cadence, scheduledFor: fired.scheduledFor,
                    osNotificationId: Self.notificationId(contactId: contact.id, kind: .cadence),
                    state: .fired, firedCycle: overdueAt
                )
            } else {
                continue
            }
            if own != desired { try await reminders.upsert(desired) }
        }
        try await carryOccasions(old: old, new: new, after: after, rows: rows, now: now)
    }

    /// The occasion half of `carryCycles`, which documents it.
    private func carryOccasions(
        old: ContactGrouping,
        new: ContactGrouping,
        after: ScheduleSnapshot,
        rows: [UUID: ScheduledReminder],
        now: Date
    ) async throws {
        let calendar = Context(now: now, global: after.window).calendar
        func isDue(_ row: ScheduledReminder) -> Bool { row.state == .pending && row.scheduledFor <= now }
        func fireTime(_ row: ScheduledReminder) -> Date? {
            row.state == .fired || isDue(row) ? row.scheduledFor : row.firedCycle
        }
        let held = await occasionsAndHeldKinds(for: after.contacts, grouping: new).held
        for contact in after.contacts where !new.isAbsorbed(contact.id) {
            let (oldFamily, newFamily) = (Set(old.family(of: contact.id)), Set(new.family(of: contact.id)))
            guard oldFamily != newFamily else { continue }
            for kind in ReminderKind.allCases where kind != .cadence {
                let id = Self.reminderID(contactId: contact.id, kind: kind)
                let own = rows[id]
                if let own, isDue(own) { continue }
                let latest = oldFamily.union(newFamily)
                    .compactMap { member -> (row: ScheduledReminder, at: Date)? in
                        guard let row = rows[Self.reminderID(contactId: member, kind: kind)],
                              let at = fireTime(row) else { return nil }
                        return (row, at)
                    }
                    .max { $0.at < $1.at }
                guard let latest else { continue }
                if let ownAt = own.flatMap(fireTime),
                   calendar.compare(latest.at, to: ownAt, toGranularity: .day) != .orderedDescending { continue }
                if var own, own.state == .pending, Self.isHeld(own, held) {
                    own.firedCycle = latest.at
                    try await reminders.upsert(own)
                    continue
                }
                try await reminders.upsert(ScheduledReminder(
                    id: id, contactId: contact.id, kind: kind,
                    occasionDate: latest.row.occasionDate, occasionLabel: latest.row.occasionLabel,
                    scheduledFor: latest.at,
                    osNotificationId: Self.notificationId(contactId: contact.id, kind: kind),
                    state: .fired, firedCycle: own.flatMap(fireTime)
                ))
            }
        }
    }
}
