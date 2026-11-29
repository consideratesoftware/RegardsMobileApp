import Foundation

// Occasion rows of a source with no known result (§9a, R66). In its own file to keep SchedulingPass.swift
// under `file_length`. Internal, not private, because the run and the notification sync call it.
extension SchedulingPass {
    /// The occasions of `targets` (with their group cards) and the kinds held per target. The unknown sources
    /// are read first: a source only becomes known, so the cache read after them is never older.
    func occasionsAndHeldKinds(
        for targets: [Contact],
        grouping: ContactGrouping?
    ) async -> (occasions: [ContactOccasion], held: [UUID: Set<ReminderKind>]) {
        let unknown = await unknownOccasionSources()
        let all = await occasions(Self.occasionCards(for: targets, grouping: grouping))
        return (all, Self.heldOccasionKinds(of: targets, from: all, grouping: grouping, unknown: unknown))
    }

    /// The occasion kinds a run must leave alone, per target, because a source that could have written them
    /// has no known result this launch (`OccasionStore.unknownSources()`). A row stores no source, so a kind
    /// is held when an unknown source could have given it: every kind while Contacts is unknown, since
    /// Contacts gives every kind; the birthday while only Calendar is unknown, unless a Contacts birthday in
    /// the target's family wins it (`occasions(of:from:grouping:)`). A held kind's pending rows and their OS
    /// requests are not rescheduled, marked or cancelled, so a failed read never loses a reminder (a regroup's
    /// carry moves only the row's `firedCycle`, `carryCycles`). The next run
    /// after a good read reconciles them. A source without permission is known, so its rows are cancelled.
    static func heldOccasionKinds(
        of targets: [Contact],
        from all: [ContactOccasion],
        grouping: ContactGrouping?,
        unknown: Set<OccasionSource>
    ) -> [UUID: Set<ReminderKind>] {
        guard !unknown.isEmpty else { return [:] }
        var held: [UUID: Set<ReminderKind>] = [:]
        for target in targets {
            if unknown.contains(.contacts) {
                held[target.id] = Set(ReminderKind.allCases.filter { $0 != .cadence })
                continue
            }
            let family = Set(grouping?.family(of: target.id) ?? [target.id])
            let contactsBirthday = all.contains {
                $0.source == .contacts && $0.kind == .birthday && family.contains($0.contactId)
            }
            if !contactsBirthday { held[target.id] = [.birthday] }
        }
        return held
    }

    /// Whether `row` is an occasion row of a kind `held` keeps for its contact.
    static func isHeld(_ row: ScheduledReminder, _ held: [UUID: Set<ReminderKind>]) -> Bool {
        held[row.contactId]?.contains(row.kind) == true
    }

    /// The days Snooze's cadence slot moves past, read as `deriveRows` reads them, so the next run rewrites
    /// nothing (R57): the nearest occurrence of each occasion kind `contact` isn't held for, and the day of
    /// each held pending row in `rows`. Here, not in `snooze`, for `file_length`.
    func occasionDays(
        of contact: Contact,
        rows: [ScheduledReminder],
        grouping: ContactGrouping?,
        context: Context
    ) async -> [Date] {
        let (all, held) = await occasionsAndHeldKinds(for: [contact], grouping: grouping)
        let found = Self.occasions(of: contact, from: all, grouping: grouping)
            .filter { held[contact.id]?.contains($0.kind) != true }
        return Self.nearestOccurrences(of: found, context: context).map(\.1)
            + Self.heldDays(of: contact.id, in: rows, held: held)
    }

    /// The `scheduledFor` of each held pending row of `contactId`, so the cadence slot still moves past
    /// a held occasion's day (§9 contract 6).
    static func heldDays(of contactId: UUID, in rows: [ScheduledReminder], held: [UUID: Set<ReminderKind>]) -> [Date] {
        rows.filter { $0.contactId == contactId && $0.state == .pending && isHeld($0, held) }.map(\.scheduledFor)
    }
}
