import Foundation
import Observation

public struct UpcomingRowState: Sendable, Identifiable, Equatable {
    public struct RowID: Sendable, Hashable {
        public let contactId: UUID
        public let kind: ReminderKind
        public let reminderId: UUID?

        public init(contactId: UUID, kind: ReminderKind, reminderId: UUID? = nil) {
            self.contactId = contactId
            self.kind = kind
            self.reminderId = reminderId
        }
    }

    public let id: RowID
    public let contactId: UUID
    public let name: String
    public let kind: ReminderKind
    public let scheduledFor: Date
    public let channel: Channel
    public let cadenceText: String?
    public let occasionText: String?
    public let timeOfDayText: String
    public let dayHeader: String

    /// The spoken VoiceOver label for this row, e.g.
    /// "Leia Organa, Jedi Order anniversary at 6:00 pm" for an occasion row,
    /// or plain "Han Solo at 6:00 pm" for a cadence row. Lives on the state,
    /// not the view, so it's unit-testable: the row previously interpolated
    /// `kind` directly and VoiceOver read the raw enum case name
    /// ("customOccasion") instead of the occasion's label.
    ///
    /// Cadence rows dropped their cadence text from the spoken label in
    /// round 12, matching `UpcomingRow.occasion`'s identical visual trim —
    /// see that property's doc comment for why (Sid's call: cadence restates
    /// `timeOfDayText`'s "when," making name + cadence + time one fact too
    /// many, the same shape Overdue's row trimmed in round 11). Occasion
    /// rows are unaffected — `occasionText` is still the one fact `time`
    /// can't supply on its own, so it still speaks. A row with no text for
    /// its kind omits the phrase rather than speaking empty.
    ///
    /// Still satisfies `ios/docs/accessibility.md`'s "labels mirror visible
    /// content" rule with no departure to record: this reads the same single
    /// fact `UpcomingRow.occasion` renders now (`occasionText` only, and
    /// only for a non-cadence row), so what's spoken always matches what's
    /// on screen.
    public var accessibilityLabel: String {
        let what = kind == .cadence ? nil : occasionText
        guard let what, !what.isEmpty else {
            return "\(name) at \(timeOfDayText)"
        }
        return "\(name), \(what) at \(timeOfDayText)"
    }
}

@Observable @MainActor
public final class UpcomingViewModel {

    public private(set) var groups: [(header: String, rows: [UpcomingRowState])] = []
    public private(set) var totalCount: Int = 0
    private(set) var loadState: RegardsLoadState = .loading

    public var horizonDays: Int { window.digestHorizonDays }

    /// The row that owns the zoom-transition source for each contact.
    ///
    /// `matchedTransitionSource` pairs a source with a destination by id, and
    /// Contact Detail's destination is keyed by contact, so the source id has
    /// to be the contact's. A contact can hold both a cadence row and an
    /// occasion row inside the horizon (on different days, §9 contract 6), so
    /// without electing an owner the same id is declared twice in one
    /// namespace and the zoom animates from an arbitrary row. The first row
    /// per contact in display order wins.
    public var transitionSourceRowIDs: Set<UpcomingRowState.RowID> {
        var seenContacts: Set<UUID> = []
        var owners: Set<UpcomingRowState.RowID> = []
        for row in groups.flatMap(\.rows) where seenContacts.insert(row.contactId).inserted {
            owners.insert(row.id)
        }
        return owners
    }

    private let contacts: any ContactRepository
    private let reminders: any ReminderRepository
    private let scheduler: SchedulingPass
    /// The display window: horizon, time zone and day headers. The snapshot's
    /// own `window` is ignored; the global editor is the only global-window
    /// writer and calls `updateWindow`.
    private(set) var window: ReminderWindow
    private let clock: () -> Date
    /// Nil when the launch has no billing, which never locks (TF-14).
    private let entitlement: EntitlementStore?
    private var loadGeneration = 0
    /// Contacts whose Caught up write is still running. A snapshot that lands
    /// before the write commits (another pass run or notification action
    /// while the write waits on SchedulingPass's lock) still has the cadence
    /// row, so `buildRows` hides it for these ids. Same rule as
    /// `OverdueViewModel.removalsInFlight`.
    private var caughtUpInFlight: Set<UUID> = []
    // `ObservationSubscriptionToken`, not a plain `Task<Void, Never>?`
    // stored property — see `OverdueViewModel`'s matching property and
    // that type's own doc comment for the full reasoning (staged review
    // round 10 coverage gap; a `deinit` directly on this `@MainActor`
    // class can't cancel a plain stored property in this language mode).
    private let observationTaskToken = ObservationSubscriptionToken()

    /// `reminders`, `scheduler`, and `window` are deliberately undefaulted.
    ///
    /// A defaulted `window` is exactly how R9 shipped: a call site that forgot
    /// to inject the persisted window silently fell back to `.defaultV1()` and
    /// the reminder-window feature became fiction on screen with nothing
    /// failing. `reminders` is the only row source, so an optional or
    /// defaulted one is a screen that silently shows nothing, and a defaulted
    /// `scheduler` would construct one over a throwaway store disconnected
    /// from `reminders`. Requiring all three makes a missed injection a
    /// compile error instead of a screen that lies.
    ///
    /// Internal, not public: `EntitlementStore` is internal.
    init(contacts: any ContactRepository,
         reminders: any ReminderRepository,
         scheduler: SchedulingPass,
         window: ReminderWindow,
         clock: @escaping () -> Date = { Date() },
         entitlement: EntitlementStore? = nil) {
        self.contacts = contacts
        self.reminders = reminders
        self.scheduler = scheduler
        self.window = window
        self.clock = clock
        self.entitlement = entitlement
    }

    /// True while the trial has ended (TF-14). Labels and hints read it.
    var isLocked: Bool { entitlement?.isLocked ?? false }

    /// The write gate. False while locked, and then the paywall opens.
    func allowsChange() -> Bool { entitlement?.allowsChange() ?? true }

    public func load() async {
        await startObservingIfNeeded()
        await performLoad()
    }

    /// Swaps in a newly saved global window and reloads, so the rows and the
    /// horizon follow it at once. The generation bump in `performLoad()` drops
    /// any in-flight load built on the old one.
    public func updateWindow(_ window: ReminderWindow) async {
        self.window = window
        await performLoad()
    }

    /// Subscribes once to `reminders.observeSchedule()` so this screen
    /// reflects any write to the schedule (a pass run, Snooze, Caught up, Log
    /// other, a notification action, a cadence or override edit) without the
    /// user leaving and returning (ARCHITECTURE.md §14 PR22: "live lists
    /// update"). Each emission is shown directly. `load()` can be called
    /// again afterward (pull-to-refresh, retry) without re-subscribing.
    ///
    /// Awaits `observeSchedule()` itself before spawning the Task that
    /// consumes it — see `OverdueViewModel`'s sibling method for why
    /// subscribing inside the spawned Task would race a write landing right
    /// after `load()` returns. `self` is re-checked weakly on every
    /// emission, not just once before the loop starts, since capturing it
    /// non-weakly would keep this subscription alive indefinitely.
    private func startObservingIfNeeded() async {
        guard observationTaskToken.task == nil else { return }
        // A placeholder, set synchronously before the first suspension
        // below: the guard above and this assignment run back-to-back with
        // no `await` between them, so no second concurrent `load()` can slip
        // between "saw nil" and "set it". See `OverdueViewModel`'s sibling.
        observationTaskToken.task = Task {}
        let updates = await reminders.observeSchedule()
        observationTaskToken.task = Task { [weak self] in
            for await snapshot in updates {
                if Task.isCancelled { return }
                guard let self else { return }
                // A bump, so a load still in flight can't overwrite this
                // newer state with what it read before.
                self.loadGeneration += 1
                self.show(self.buildRows(from: snapshot, now: self.clock()))
            }
            // See `OverdueViewModel.startObservingIfNeeded`'s sibling comment:
            // the stream ending without this Task being cancelled must clear
            // the token's task too, or `load()` never re-subscribes.
            guard let self, !Task.isCancelled else { return }
            self.observationTaskToken.task = nil
        }
    }

    private func performLoad() async {
        loadGeneration += 1
        let generation = loadGeneration
        if loadState != .loaded {
            loadState = .loading
        }
        do {
            let snapshot = try await reminders.fetchSchedule()
            guard generation == loadGeneration else { return }
            show(buildRows(from: snapshot, now: clock()))
        } catch {
            guard generation == loadGeneration else { return }
            let errorType = String(describing: type(of: error))
            Self.log.error("failed to load the schedule: \(errorType, privacy: .public)")
            groups = []
            totalCount = 0
            loadState = .failed
        }
    }

    private func show(_ rows: [UpcomingRowState]) {
        totalCount = rows.count
        groups = group(rows: rows)
        loadState = .loaded
    }

    static let log = RegardsLogger.feature("Upcoming")

    /// Opens the contact's preferred channel from a row tap, with the same
    /// rules as `OverdueViewModel.openChannel`. The contact is fetched fresh
    /// and the list reloads either way. While locked nothing is logged.
    func openChannel(contactId: UUID, using deepLinker: DeepLinker) async -> ChannelAlert? {
        let alert = await ChannelAction.open(
            contactId: contactId, contacts: contacts, scheduler: scheduler, deepLinker: deepLinker,
            recordsInteraction: !isLocked
        )
        await performLoad()
        return alert
    }

    /// "Mark caught up" from an Upcoming row: logs the interaction and moves
    /// `lastInteractedAt`, then removes only the contact's *cadence* row from
    /// view immediately rather than waiting for the next full `load()`
    /// (mirrors `OverdueViewModel.markCaughtUp`). An occasion row (birthday,
    /// anniversary) for the same contact is left alone: §9 contract 6 gives
    /// occasions precedence over a same-day cadence reminder, and
    /// `InteractionLogging.markCaughtUp` never touches occasion
    /// `ScheduledReminder` rows, so removing an occasion row here would show
    /// state this action didn't actually produce. A failure restores the
    /// true state with a fresh `load()` instead of re-inserting rows locally.
    ///
    /// Returns whether the write succeeded so the screen can gate its
    /// VoiceOver announcement on it — mirrors `OverdueViewModel.markCaughtUp`.
    ///
    /// The writes are one `SchedulingPass.recordInteraction` call, which
    /// clears any snooze first and writes the contact's next cadence row.
    ///
    /// Reloads on success too: the optimistic update above only *removes*
    /// the cadence row, but a freshly caught-up contact can legitimately owe
    /// a *new* one inside the horizon.
    ///
    /// `loadGeneration` is bumped synchronously with the optimistic mutation
    /// below, mirroring `OverdueViewModel.markCaughtUp` — a `load()` already
    /// in flight when this is called has captured its own `generation`, and
    /// without this bump it could finish afterward and overwrite the
    /// optimistic removal with stale, pre-action rows. The explicit
    /// `performLoad()` on success below masks the race most of the time
    /// (correct data lands moments later), but the stale row can still
    /// flash back for a frame before that happens.
    @discardableResult
    public func markCaughtUp(contactId: UUID) async -> Bool {
        guard allowsChange() else { return false }
        loadGeneration += 1
        caughtUpInFlight.insert(contactId)
        groups = groups.map { header, rows in
            (header, rows.filter { !($0.contactId == contactId && $0.kind == .cadence) })
        }.filter { !$0.rows.isEmpty }
        totalCount = groups.reduce(0) { $0 + $1.rows.count }
        do {
            try await scheduler.recordInteraction(contactId: contactId, .caughtUp)
            caughtUpInFlight.remove(contactId)
            await performLoad()
            return true
        } catch {
            let errorType = String(describing: type(of: error))
            Self.log.error("failed to mark caught up: \(errorType, privacy: .public)")
            // Before the reload, so a failed write brings the row back.
            caughtUpInFlight.remove(contactId)
            await performLoad()
            return false
        }
    }

    // MARK: - Row building

    /// Every row is a persisted row of one snapshot (§9a, R10): pending or
    /// fired, for a contact in that snapshot, with
    /// `startOfToday <= scheduledFor < horizonEnd` in the window's zone. A
    /// row that fired today stays until its local day ends (§9 contract 4);
    /// an older day and the exclusive horizon end stay out. Cancelled and
    /// caught-up rows never show. A cadence row shows only while its contact
    /// is cadence-eligible. The pass already applied the window, the snooze
    /// floor and contract 6, so this view model does no slot math.
    private func buildRows(from snapshot: ScheduleSnapshot, now: Date) -> [UpcomingRowState] {
        let calendar = Self.gregorianCalendar(for: window.timeZone)
        // Falling back to `now` would collapse the horizon to zero width and
        // silently empty the screen — the worst failure shape, because it is
        // indistinguishable from "nothing is coming up". Degrade to elapsed
        // time instead: a superset that may include an extra row across a DST
        // boundary, which is visible and harmless, rather than a subset that
        // hides real reminders.
        let horizonEnd = calendar.date(byAdding: .day, value: horizonDays, to: now)
            ?? now.addingTimeInterval(TimeInterval(horizonDays) * 86_400)
        let startOfToday = calendar.startOfDay(for: now)
        let contactsByID = Dictionary(
            snapshot.contacts.map { ($0.id, $0) },
            // The snapshot holds each contact once; keep the first if not.
            uniquingKeysWith: { first, _ in first }
        )
        // An absorbed card's cadence row is history from before its merge
        // (TF-10); the group's row is the face's, so it is hidden. Its
        // occasion rows still show: occasions stay per card until TF-12.
        let grouping = snapshot.grouping
        var rows: [UpcomingRowState] = []
        for reminder in snapshot.reminders {
            guard reminder.state == .pending || reminder.state == .fired,
                  reminder.scheduledFor >= startOfToday,
                  reminder.scheduledFor < horizonEnd,
                  let contact = contactsByID[reminder.contactId] else { continue }
            let id: UpcomingRowState.RowID
            let cadenceText: String?
            let occasionText: String?
            if reminder.kind == .cadence {
                guard contact.isCadenceEligible, !caughtUpInFlight.contains(contact.id),
                      !grouping.isAbsorbed(contact.id),
                      let cadence = contact.cadenceDays else { continue }
                // One cadence row per contact (the pass's deterministic id),
                // so the contact and kind are the identity.
                id = .init(contactId: contact.id, kind: .cadence)
                cadenceText = CadenceDescriptor.describe(days: cadence)
                occasionText = nil
            } else {
                id = .init(contactId: contact.id, kind: reminder.kind, reminderId: reminder.id)
                cadenceText = nil
                if let label = reminder.occasionLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !label.isEmpty {
                    occasionText = label
                } else {
                    occasionText = switch reminder.kind {
                    case .birthday: "Birthday"
                    case .anniversary: "Anniversary"
                    case .customOccasion: "Occasion"
                    case .cadence: ""
                    }
                }
            }
            rows.append(UpcomingRowState(
                id: id,
                contactId: contact.id,
                name: contact.displayName,
                kind: reminder.kind,
                scheduledFor: reminder.scheduledFor,
                channel: contact.preferredChannel,
                cadenceText: cadenceText,
                occasionText: occasionText,
                timeOfDayText: Self.format(time: reminder.scheduledFor, timezone: window.timeZone),
                dayHeader: Self.format(dayHeader: reminder.scheduledFor, now: now, timezone: window.timeZone)
            ))
        }

        return rows.sorted {
            if $0.scheduledFor != $1.scheduledFor {
                return $0.scheduledFor < $1.scheduledFor
            }
            if $0.contactId != $1.contactId {
                return $0.contactId.uuidString < $1.contactId.uuidString
            }
            if $0.kind != $1.kind {
                return $0.kind.rawValue < $1.kind.rawValue
            }
            return ($0.id.reminderId?.uuidString ?? "") < ($1.id.reminderId?.uuidString ?? "")
        }
    }

    private func group(rows: [UpcomingRowState]) -> [(header: String, rows: [UpcomingRowState])] {
        var ordered: [(String, [UpcomingRowState])] = []
        var seen: [String: Int] = [:]
        for row in rows {
            if let idx = seen[row.dayHeader] {
                ordered[idx].1.append(row)
            } else {
                seen[row.dayHeader] = ordered.count
                ordered.append((row.dayHeader, [row]))
            }
        }
        return ordered
    }
}
