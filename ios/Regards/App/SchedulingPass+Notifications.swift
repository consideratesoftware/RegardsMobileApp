import Foundation

// The OS half of the pass (§9a, R57). In its own file to keep the actor body
// under `type_body_length`. After every run and every Snooze, the pass makes
// the OS pending list match its rows. The diff keeps no state of its own: it
// compares what the rows want now with what the center says is pending.
extension SchedulingPass {
    /// iOS keeps at most 64 pending requests per app. The pass keeps the
    /// nearest 60 and leaves 4 spare (§9 platform nuance).
    static let pendingRequestBudget = 60
    static let pendingRequestLimit = 64

    /// A row this run wrote fired is delivered now, unless the row it replaced was already fired at the
    /// same `scheduledFor`: that cycle's notification already went out (or was refused), so a rewrite of
    /// its cycle or a re-derived same slot delivers nothing. A row is delivered at most once, by the run
    /// that first wrote it fired at that time (retry ruling, §9a).
    static func isNewDelivery(_ desired: ScheduledReminder, existing: ScheduledReminder?) -> Bool {
        guard desired.state == .fired else { return false }
        guard let existing else { return true }
        return !(existing.state == .fired && existing.scheduledFor == desired.scheduledFor)
    }

    /// Makes the OS pending list match the rows, with the run's own `now`. Never throws: an OS failure
    /// must not fail a run, because a denied permission would then fail every editor save.
    ///
    /// 1. Re-read the snapshot after the run's writes. Plan across every snapshot contact, in
    ///    `run(for:)` too, because a digest spans contacts.
    /// 2. The future set: pending rows with `scheduledFor > now`, cadence rows and occasions that will
    ///    notify, nearest 60 by (fire date, identifier), or fewer so the immediate ones fit under 64.
    /// 3. Cancel every pending request with a fire date after `readAt` (the clock read right after the
    ///    pending list) that the future set lacks or holds with another value. A request at or before
    ///    `readAt` is firing (a forward clock jump, or its time passed during the run) and stays.
    ///    Cancelling a changed one first means a refused add (no permission) leaves nothing stale.
    /// 4. Add the immediate deliveries, then each future request that isn't pending as planned and has
    ///    a fire date after `readAt`. One cutoff on both sides: whatever step 3 cancels because its plan
    ///    changed is added back in its new form, and a firing request is neither cancelled nor added.
    ///
    /// A held occasion row's request (`heldOccasionKinds`) is left as it is: never added, never cancelled.
    /// It takes a budget slot only while it is pending with a fire date after `readAt`, so a held row with
    /// no request never pushes a cadence request out.
    ///
    /// Accepted residual: if the re-read throws, this run's immediate deliveries are lost (the contact
    /// still shows in Overdue), and the next run's sync fixes the future requests.
    func syncNotifications(now: Date, delivering: [ScheduledReminder]) async {
        guard let notifications else { return }
        let fresh: ScheduleSnapshot
        do {
            fresh = try await reminders.fetchSchedule()
        } catch {
            // The type only: an error can carry row or contact values.
            let errorType = String(describing: type(of: error))
            Self.log.error("notification sync skipped: \(errorType, privacy: .public)")
            return
        }
        let names = Dictionary(fresh.contacts.map { ($0.id, $0.firstName) }, uniquingKeysWith: { first, _ in first })

        // An occasion row whose fire time falls in quiet hours past its day keeps its row and never
        // notifies (§9 contract 4). Re-derived as the run derived it.
        let context = Context(now: now, global: fresh.window)
        let grouping = fresh.grouping
        let (allOccasions, held) = await occasionsAndHeldKinds(for: fresh.contacts, grouping: grouping)
        var notifyingOccasionIds = Set<UUID>()
        for contact in fresh.contacts {
            let effective = contact.reminderWindowOverride ?? context.global
            let occurrences = Self.nearestOccurrences(
                of: Self.occasions(of: contact, from: allOccasions, grouping: grouping),
                context: context
            )
            for (occasion, occurrence) in occurrences
            where context.engine.occasionFireDate(
                for: occurrence, in: effective, timeZone: context.calendar.timeZone
            ) != nil {
                notifyingOccasionIds.insert(Self.reminderID(contactId: contact.id, kind: occasion.kind))
            }
        }

        let futureRows = fresh.reminders.filter {
            $0.state == .pending && $0.scheduledFor > now
                && ($0.kind == .cadence || notifyingOccasionIds.contains($0.id)) && !Self.isHeld($0, held)
        }
        let heldIds = Set(
            fresh.reminders.filter { $0.state == .pending && Self.isHeld($0, held) }.map(\.osNotificationId))

        let pending = await notifications.pendingRequests()
        // The run's writes and reads took real time, so iOS may have delivered a request due after
        // `now` before this read. A future request missing from the list then is skipped, never added
        // again, because the add would deliver at once: a second notification for that cycle. The next
        // run marks its row fired. Accepted residual: a row first planned in that gap never notifies.
        // Accepted residual: a firing request whose plan changed (a contact joined its slot, or it was
        // caught up) still fires as it was. Cancelling it would lose the cycle, since its replacement
        // is past the cutoff too.
        let readAt = clock()
        let pendingById = Dictionary(pending.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        // Only a held request iOS still has to fire takes a slot. A held row with no request, or one already
        // fired, costs nothing: counting every held row cancelled cadence requests on a failed read.
        let heldPending = pending.filter { $0.fireDate > readAt && heldIds.contains($0.identifier) }.count
        let immediate = Self.notificationRequests(for: delivering, names: names)
        // The adds go out back to back, so iOS may still count an immediate one when the next add lands.
        // The future set leaves room for every immediate one under the 64 limit.
        let budget = max(0, min(Self.pendingRequestBudget, Self.pendingRequestLimit - immediate.count) - heldPending)
        let future = Array(Self.notificationRequests(for: futureRows, names: names).prefix(budget))
        let futureById = Dictionary(future.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let cancels = pending
            .filter { $0.fireDate > readAt && futureById[$0.identifier] != $0 && !heldIds.contains($0.identifier) }
            .map(\.identifier)
            .sorted()
        if !cancels.isEmpty { await notifications.cancel(identifiers: cancels) }

        var failures = 0
        var lastErrorType = ""
        let adds = immediate + future.filter { $0.fireDate > readAt && pendingById[$0.identifier] != $0 }
        for request in adds {
            do {
                try await notifications.schedule(request)
            } catch {
                failures += 1
                lastErrorType = String(describing: type(of: error))
            }
        }
        if failures > 0 {
            // Never the request: its body holds a display name.
            Self.log.error("\(failures, privacy: .public) notification adds failed: \(lastErrorType, privacy: .public)")
        }
    }

    // MARK: - Planner

    /// The OS requests for `rows`, sorted by (fire date, identifier). Pure, so the copy and grouping are
    /// tested without a pass. A row whose contact has no name in `names` is dropped. Every fire date is
    /// floored to the whole second, as the center stores it. Cadence rows sharing that second become one
    /// `digest-{epochSeconds}` request when there are 2 or more; occasions are never grouped. Titles are
    /// empty (owner ruling: iOS shows "Regards"). Visible text holds first names only (`Contact.firstName`).
    static func notificationRequests(
        for rows: [ScheduledReminder],
        names: [UUID: String]
    ) -> [ReminderNotificationRequest] {
        var requests: [ReminderNotificationRequest] = []
        var cadenceBySecond: [Date: [(row: ScheduledReminder, name: String)]] = [:]
        for row in rows {
            guard let name = names[row.contactId] else { continue }
            let second = Date(timeIntervalSince1970: row.scheduledFor.timeIntervalSince1970.rounded(.down))
            if row.kind == .cadence {
                cadenceBySecond[second, default: []].append((row, name))
            } else {
                requests.append(ReminderNotificationRequest(
                    identifier: row.osNotificationId,
                    title: "",
                    body: occasionBody(kind: row.kind, label: row.occasionLabel, name: name),
                    fireDate: second,
                    kind: .occasion(contactId: row.contactId)
                ))
            }
        }
        for (second, members) in cadenceBySecond {
            if members.count == 1, let only = members.first {
                requests.append(ReminderNotificationRequest(
                    identifier: only.row.osNotificationId,
                    title: "",
                    body: "Time to catch up with \(only.name).",
                    fireDate: second,
                    kind: .cadence(contactId: only.row.contactId)
                ))
            } else {
                let sorted = members
                    .sorted { ($0.name, $0.row.contactId.uuidString) < ($1.name, $1.row.contactId.uuidString) }
                    .map(\.name)
                requests.append(ReminderNotificationRequest(
                    identifier: "digest-\(Int(second.timeIntervalSince1970))",
                    title: "",
                    body: digestBody(names: sorted),
                    fireDate: second,
                    kind: .digest
                ))
            }
        }
        return requests.sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
    }

    /// Owner rulings 2026-11-03/04/08: the first 3 names in order, "and" before the last one, and a count
    /// for the rest. `names` has at least 2 entries, already sorted.
    static func digestBody(names: [String]) -> String {
        switch names.count {
        case 0, 1:
            return "\(names.first ?? "Someone") is overdue."
        case 2:
            return "\(names[0]) and \(names[1]) are overdue."
        case 3:
            return "\(names[0]), \(names[1]), and \(names[2]) are overdue."
        default:
            return "\(names[0]), \(names[1]), \(names[2]), and \(names.count - 3) more are overdue."
        }
    }

    /// A custom occasion with no label reads "Occasion".
    static func occasionBody(kind: ReminderKind, label: String?, name: String) -> String {
        switch kind {
        case .birthday:
            return "🎂 It's \(name)'s birthday today."
        case .anniversary:
            return "It's \(name)'s anniversary today."
        case .customOccasion, .cadence:
            return "\(label ?? "Occasion") today: \(name)."
        }
    }
}
