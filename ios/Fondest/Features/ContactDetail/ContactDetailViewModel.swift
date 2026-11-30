import Foundation
import Observation

@Observable @MainActor
public final class ContactDetailViewModel {

    public struct InteractionEntry: Sendable, Identifiable, Equatable {
        public let id: UUID
        public let dateLabel: String
        public let descriptionLabel: String

        /// The spoken VoiceOver label for this interaction row, e.g.
        /// "3 days ago, Caught up, WhatsApp".
        ///
        /// The visual `descriptionLabel` separates its parts with a middle
        /// dot; VoiceOver reads that character aloud, so the spoken form
        /// substitutes a comma to get a natural pause instead. This lives on
        /// the entry, not in the view, so it is unit-testable — matching
        /// `UpcomingRowState.accessibilityLabel`.
        public var accessibilityLabel: String {
            let spoken = descriptionLabel.replacingOccurrences(of: " · ", with: ", ")
            guard !spoken.isEmpty else { return dateLabel }
            return "\(dateLabel), \(spoken)"
        }
    }

    /// The card this screen shows and acts on: the tapped card, or its
    /// merged group's face (TF-10). Every action and reminder read uses its
    /// id, which is the id the pass writes the group's cadence row under.
    public private(set) var contact: Contact?
    /// `contact` first, then the other active cards of its merged group.
    /// Just `contact` when it stands alone.
    public private(set) var cards: [Contact] = []
    /// The latest `lastInteractedAt` across `cards` and the group's archived
    /// cards (`ContactGrouping.latestInteraction`), the anchor the pass uses
    /// for a group (§7). Read only: the `Contact` is never written.
    public private(set) var groupLastInteractedAt: Date?
    /// The last 8 interactions across `cards`, newest first.
    public private(set) var interactions: [InteractionEntry] = []
    /// The contact's pending cadence reminder's `scheduledFor`, refreshed on
    /// every `load()` — R56's fix (ARCHITECTURE.md). `nil` when nothing is
    /// pending. Read through `scheduler.pendingSnoozeDate(contactId:)`
    /// rather than a `ReminderRepository` of this view model's own; see that
    /// method's doc comment for why. `overdueSummary` below is the only
    /// current reader.
    public private(set) var pendingSnoozeDate: Date?
    /// The pending cadence row's `scheduledFor` while it is still ahead,
    /// from `scheduler.nextReminderDate(contactId:)` on every `load()`
    /// (TF-07g, R11). `nil` when there is none or the read failed.
    public private(set) var nextReminderDate: Date?
    /// Whether the last pass run found this contact's effective window has
    /// zero capacity (§9 contract 2), read on every `load()`.
    public private(set) var windowNeverOpens = false

    private let contacts: any ContactRepository
    private let interactionsRepo: any InteractionRepository
    private let scheduler: SchedulingPass
    private let contactId: UUID
    /// `contactId`'s group face from the last load; `contactId` until then.
    private var faceId: UUID
    private let clock: () -> Date
    private let calendar: Calendar
    /// Nil when the launch has no billing, which never locks (TF-14).
    private let entitlement: EntitlementStore?

    /// `calendar` is injected so tests can pin the day math to a fixed TZ;
    /// see sibling note in `OverdueViewModel` on the intentional
    /// user-local-vs-window-TZ split. Internal, not public:
    /// `EntitlementStore` is internal.
    init(contactId: UUID,
         contacts: any ContactRepository,
         interactionsRepo: any InteractionRepository,
         scheduler: SchedulingPass,
         clock: @escaping () -> Date = { Date() },
         calendar: Calendar = .current,
         entitlement: EntitlementStore? = nil) {
        self.contactId = contactId
        self.faceId = contactId
        self.contacts = contacts
        self.interactionsRepo = interactionsRepo
        self.scheduler = scheduler
        self.clock = clock
        self.calendar = calendar
        self.entitlement = entitlement
    }

    /// True while the trial has ended (TF-14). Labels and hints read it.
    var isLocked: Bool { entitlement?.isLocked ?? false }

    /// The write gate. False while locked, and then the paywall opens. The
    /// screen also calls it before opening Log other's sheet, the window
    /// editor and the channel sheet.
    func allowsChange() -> Bool { entitlement?.allowsChange() ?? true }

    public var contactID: UUID {
        contactId
    }

    /// Bumped on every `load()`; a load whose generation is stale by the
    /// time it resumes discards its results rather than overwriting a
    /// newer one's. Mirrors the two list view models.
    private var loadGeneration = 0

    public func load() async {
        // Same generation guard `OverdueViewModel.performLoad` and
        // `UpcomingViewModel.performLoad` carry, and for the same reason —
        // this screen was the one sibling that never got it (staged review
        // round 20). Every PR22 action here (`markCaughtUp`, `logOther`,
        // `snooze`) fires its own untracked `Task` ending in a second
        // `load()`, and nothing disables the buttons in between, so two
        // loads overlap readily. Without this, a stale load that started
        // first but finished last overwrites the newer one's state — worst
        // through the `catch` below, which nils `contact` outright and would
        // flash "N days overdue" back onto a screen whose action had just
        // succeeded. Exactly the false-success class R56 fixed for
        // `overdueSummary`.
        loadGeneration += 1
        let generation = loadGeneration
        // The group read comes first, so every read below uses the face. A
        // failed read shows the tapped card alone, as before TF-10.
        let grouping: ContactGrouping?
        do {
            grouping = try await scheduler.currentGrouping()
        } catch {
            Self.log.error("failed to read groups: \(String(describing: type(of: error)), privacy: .public)")
            grouping = nil
        }
        guard generation == loadGeneration else { return }
        let faceId = grouping?.faceId(of: contactId) ?? contactId
        self.faceId = faceId
        do {
            let fetched = try await contacts.fetch(id: faceId)
            guard generation == loadGeneration else { return }
            contact = fetched
            let others = (grouping?.cards(of: faceId) ?? []).filter { $0.id != faceId }
            let family = (fetched.map { [$0] } ?? []) + others
            cards = family
            groupLastInteractedAt = fetched.flatMap { grouping?.latestInteraction(of: $0) ?? $0.lastInteractedAt }
            var logs: [InteractionLog] = []
            for card in family {
                logs += try await interactionsRepo.fetchRecent(forContact: card.id, limit: 8)
            }
            logs = Array(logs.sorted {
                $0.occurredAt != $1.occurredAt ? $0.occurredAt > $1.occurredAt : $0.id.uuidString < $1.id.uuidString
            }.prefix(8))
            guard generation == loadGeneration else { return }
            // `logs.map(Self.toEntry)` would pass a `@MainActor`-isolated
            // function reference into `Array.map`'s nonisolated parameter
            // type — Swift 6 strict concurrency rejects it. The `for` loop
            // stays on the enclosing MainActor and calls `toEntry`
            // directly, no isolation crossing.
            var entries: [InteractionEntry] = []
            entries.reserveCapacity(logs.count)
            for log in logs { entries.append(Self.toEntry(log)) }
            interactions = entries
            // A failed snooze lookup degrades to "nothing known pending"
            // instead of failing the whole load (R56) — mirrors
            // `OverdueViewModel.performLoad`'s identical tolerance for its
            // own `fetchAllPending()` read: `contact`/`interactions` above
            // already succeeded, so losing only the snooze lookup is far
            // less harmful than blanking the screen over it.
            do {
                let pending = try await scheduler.pendingSnoozeDate(contactId: faceId)
                guard generation == loadGeneration else { return }
                pendingSnoozeDate = pending
            } catch {
                guard generation == loadGeneration else { return }
                Self.log.error(
                    "failed to load snooze for \(self.contactId, privacy: .private): \(error, privacy: .private)"
                )
                pendingSnoozeDate = nil
            }
            // Same tolerance as the snooze lookup: a failed read hides the
            // Next reminder row instead of blanking the screen.
            do {
                let next = try await scheduler.nextReminderDate(contactId: faceId)
                guard generation == loadGeneration else { return }
                nextReminderDate = next
            } catch {
                guard generation == loadGeneration else { return }
                Self.log.error(
                    "failed to load next reminder for \(self.contactId, privacy: .private): \(error, privacy: .private)"
                )
                nextReminderDate = nil
            }
            let zeroCapacity = await scheduler.zeroCapacityContactIds
            guard generation == loadGeneration else { return }
            windowNeverOpens = zeroCapacity.contains(faceId)
        } catch {
            guard generation == loadGeneration else { return }
            Self.log.error(
                "failed to load contact \(self.contactId, privacy: .private): \(error, privacy: .private)"
            )
            contact = nil
            cards = []
            groupLastInteractedAt = nil
            interactions = []
            pendingSnoozeDate = nil
            nextReminderDate = nil
            windowNeverOpens = false
        }
    }

    static let log = FondestLogger.feature("ContactDetail")

    // MARK: - Actions (R11 / PR22)

    /// "Caught up": logs a `.reminderCaughtUp` interaction against the
    /// contact's preferred channel through `SchedulingPass.recordInteraction`,
    /// which also clears any pending snooze and reschedules (its doc has the
    /// ordering and the restore on failure), then reloads so the
    /// interactions list and derived labels reflect it immediately.
    ///
    /// The catch block reloads too: logging appends, then moves
    /// `lastInteractedAt`, with no compensation if the second half fails, so
    /// only a reload shows what actually persisted.
    ///
    /// Returns whether the write succeeded so `ContactDetailScreen` can gate
    /// its VoiceOver announcement on it: announcing "marked caught up"
    /// against a write that then failed would tell a VoiceOver user
    /// something that didn't happen.
    @discardableResult
    public func markCaughtUp() async -> Bool {
        guard allowsChange() else { return false }
        do {
            try await scheduler.recordInteraction(contactId: faceId, .caughtUp)
            await load()
            return true
        } catch {
            Self.log.error(
                "failed to mark caught up for \(self.contactId, privacy: .private): \(error, privacy: .private)"
            )
            await load()
            return false
        }
    }

    /// "Log other channel…": the same downstream effect as `markCaughtUp`,
    /// logged as `.manual` against the channel the user actually used.
    /// Same pass call, reloads and return value as `markCaughtUp`.
    @discardableResult
    public func logOther(channel: Channel) async -> Bool {
        guard allowsChange() else { return false }
        do {
            try await scheduler.recordInteraction(contactId: faceId, .other(channel))
            await load()
            return true
        } catch {
            Self.log.error(
                "failed to log other channel for \(self.contactId, privacy: .private): \(error, privacy: .private)"
            )
            await load()
            return false
        }
    }

    /// "Open <Channel>": opens the preferred channel through
    /// `ChannelAction`, then reloads so a logged open shows in the
    /// interactions list and the status. Returns the alert to show, or nil.
    /// While locked nothing is logged.
    func openChannel(contactId: UUID, using deepLinker: DeepLinker) async -> ChannelAlert? {
        let alert = await ChannelAction.open(
            contactId: contactId, contacts: contacts, scheduler: scheduler, deepLinker: deepLinker,
            recordsInteraction: !isLocked
        )
        await load()
        return alert
    }

    /// "Snooze 1 week": pushes the contact's cadence reminder to the first
    /// window slot at least 7 days out through `SchedulingPass`. No interaction is
    /// logged and `lastInteractedAt` is untouched (decision #31).
    ///
    /// Reloads on success (R56 fix, staged review): `load()` now also reads
    /// `pendingSnoozeDate`, which `overdueSummary` consults to suppress
    /// overdue state while the snooze is still pending — without a reload
    /// here, the screen kept reading "N days overdue" from the pre-snooze
    /// snapshot until some *unrelated* trigger (a tab switch, a pop/push)
    /// happened to reload it. Most other screen labels (`cadenceLabel`, `lastTalkedLabel`)
    /// are untouched by a snooze and simply re-derive the same values.
    ///
    /// Returns whether the write succeeded — see `markCaughtUp`'s doc
    /// comment for why the screen needs this.
    ///
    /// Gated on `contact.isActive` (staged review round 7): `load()` fetches
    /// through `contacts.fetch(id:)`, which — unlike `fetchTracked()` —
    /// doesn't filter `archivedAt`, so a contact this screen already has
    /// open can be archived out from under it by a concurrent
    /// `ContactsReconciler` pass mid-session, with Snooze staying tappable.
    /// `SchedulingPass.snooze` checks tracked, cadence, and active itself
    /// (R54), so this guard covers only that archived-after-`load()` race,
    /// on the screen's side, before the pass is asked.
    ///
    /// Re-fetches rather than checking the cached `self.contact` (staged
    /// review round 10, fixing what round 7 shipped): `self.contact` is a
    /// snapshot from the *last* `load()`, so checking it instead of a fresh
    /// read left exactly the race this guard exists to close — a contact
    /// archived after this screen's `load()` but before this tap still
    /// read as active from the stale snapshot and got a snooze written
    /// anyway. `OverdueViewModel.snooze` re-fetches for the identical
    /// reason; this now matches it. A failed re-fetch is treated the same
    /// as "inactive" — there's nothing else safe to do with an unreadable
    /// precondition — but logged distinctly so it doesn't read as a silent
    /// no-op.
    @discardableResult
    public func snooze() async -> Bool {
        guard allowsChange() else { return false }
        let freshContact: Contact?
        do {
            freshContact = try await contacts.fetch(id: faceId)
        } catch {
            Self.log.error(
                "failed to verify \(self.contactId, privacy: .private) is active: \(error, privacy: .private)"
            )
            freshContact = nil
        }
        guard let freshContact, freshContact.isActive else { return false }
        do {
            // `SchedulingPass.snooze` checks tracked, cadence, and active
            // itself (R54); the `isActive` guard above is the screen's own
            // check for the archived-after-`load()` race. This screen offers
            // Snooze only for a contact that was `isCadenceEligible` at its
            // last load, so `wrote` is false when tracking or cadence changed
            // since, the contact was archived after the check above, or
            // `snooze`'s own fetch failed.
            // Propagated rather than assumed, so those cases and any future
            // caller get an honest `false`.
            let wrote = try await scheduler.snooze(contactId: faceId)
            if wrote { await load() }
            return wrote
        } catch {
            Self.log.error(
                "failed to snooze \(self.contactId, privacy: .private): \(error, privacy: .private)"
            )
            return false
        }
    }

    // MARK: - Formatters (constructed once, locale-pinned)
    //
    // `@MainActor` because `static let` on an `@MainActor` class doesn't
    // inherit the class's actor isolation, and `DateFormatter` isn't
    // Sendable — Swift 6 strict concurrency flags a shared non-Sendable
    // static otherwise. This formatter has no timezone (it's device-local
    // short date), so unlike `UpcomingViewModel` it doesn't need a per-TZ
    // cache — one instance is enough.
    @MainActor
    static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MMM d"
        return df
    }()

    @MainActor
    static func toEntry(_ log: InteractionLog) -> InteractionEntry {
        let channel = log.channel?.displayName ?? "Manual"
        let source: String
        switch log.source {
        case .manual:             source = "manual log"
        case .reminderTap:        source = "opened"
        case .reminderCaughtUp:   source = "reminder caught up"
        }
        return InteractionEntry(
            id: log.id,
            dateLabel: shortDateFormatter.string(from: log.occurredAt),
            descriptionLabel: "\(channel) · \(source)"
        )
    }

    // MARK: - Derived strings for the view

    public var priorityLabel: String {
        switch contact?.priorityTier {
        case .innerCircle?:  return "inner circle"
        case .close?:        return "close friend"
        case .regular?:      return "regular"
        case .acquaintance?: return "acquaintance"
        case nil:            return ""
        }
    }

    public var cadenceLabel: String {
        guard let days = contact?.cadenceDays else { return "not tracked" }
        return CadenceDescriptor.describe(days: days)
    }

    /// Whether the "Reminder window" row and its Change button show. Same
    /// gate as the Snooze button (`isCadenceEligible`): only an active,
    /// tracked contact with a cadence gets a cadence reminder, and the
    /// override write refuses an archived one.
    public var canEditReminderWindow: Bool {
        contact?.isCadenceEligible ?? false
    }

    /// The Next reminder row's value, or nil to hide the row: no eligible
    /// contact, no pending slot, or the slot is no longer ahead of `clock()`.
    /// The screen re-reads this at the slot (`TimelineView`), so the row
    /// hides itself when the reminder fires.
    public var nextReminderLabel: String? {
        let now = clock()
        guard canEditReminderWindow, let date = nextReminderDate, date > now else { return nil }
        return Self.nextReminderText(for: date, now: now, calendar: calendar)
    }

    /// Whether the Reminder window row shows the zero-capacity badge.
    public var showsWindowNeverOpens: Bool {
        canEditReminderWindow && windowNeverOpens
    }

    /// The badge copy. It names only catch-up reminders and never says "no
    /// reminders": occasion rows ignore window capacity (§9 contract 4).
    /// `nonisolated`: a Sendable constant, so any caller reads it off the main
    /// actor. CI's older compiler needs the isolation spelled out.
    public nonisolated static let windowNeverOpensMessage = "This window never opens, so catch-up reminders can't fire."

    /// "Today, 6:30 pm", "Tomorrow, 9:00 am" or "Tue Dec 3, 9:00 am", in
    /// `calendar`'s zone. Today and Tomorrow compare calendar days, so a
    /// 23- or 25-hour DST day still reads Tomorrow.
    /// `nonisolated`: it builds a string from its arguments and reads no view
    /// model state, so a nonisolated test can call it on CI's older compiler.
    nonisolated static func nextReminderText(for date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "h:mm a"
        let time = formatter.string(from: date).lowercased()
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
        ).day
        switch days {
        case 0: return "Today, \(time)"
        case 1: return "Tomorrow, \(time)"
        default:
            formatter.dateFormat = "EEE MMM d"
            return "\(formatter.string(from: date)), \(time)"
        }
    }

    /// Folds in a pending snooze (R56 fix, promoted from deferred at staged
    /// review): previously computed purely from `Contact`'s own fields —
    /// `cadenceDays`, `lastInteractedAt`, `createdAt` — with no read of any
    /// pending `ScheduledReminder`, so right after a successful Snooze this
    /// kept reporting "N days overdue" against stale cadence math — a
    /// user-visible false statement on the success path. VoiceOver already
    /// stopped announcing it (by not moving focus there), which suppressed
    /// the symptom for that one audience and left a sighted user reading
    /// something false; this closes it for both. Mirrors
    /// `OverdueViewModel.makeOverdueRow`'s identical guard: a pending snooze
    /// still in the future suppresses overdue state entirely, not just
    /// trims the day count. `pendingSnoozeDate` is refreshed by `load()`
    /// through `scheduler.pendingSnoozeDate(contactId:)` — see that
    /// property's own doc comment for why this didn't need TF-07/PR25's
    /// full `ReminderRepository` wiring after all.
    public var overdueSummary: (days: Int, isOverdue: Bool) {
        // Same gate as `OverdueViewModel.makeOverdueRow` and this screen's
        // Snooze button, so a 0-day cadence never reads as overdue.
        guard let c = contact, c.isCadenceEligible, let cadence = c.cadenceDays else {
            return (0, false)
        }
        // Mirrors `OverdueViewModel.makeOverdueRow`'s `if let snoozedUntil,
        // snoozedUntil > now { return nil }` — a pending-and-future snooze
        // means the contact is not overdue *right now*, full stop, not
        // merely "overdue by fewer days than the stale cadence math says."
        if let pendingSnoozeDate, pendingSnoozeDate > clock() {
            return (0, false)
        }
        // `?? c.createdAt`, not `lastInteractedAt` alone: the never-contacted
        // anchor (decision #29 / R8) — `OverdueViewModel.makeOverdueRow` and
        // `UpcomingViewModel.buildRows` both fall back to `createdAt` for a
        // tracked contact never yet logged as contacted. Guarding this
        // property on `lastInteractedAt` being non-nil was a third,
        // disagreeing implementation: it reported "on track" for exactly the
        // contacts the other two screens correctly show as overdue.
        // TF-10: the group's latest interaction, as the pass anchors it.
        let last = groupLastInteractedAt ?? c.createdAt
        let overdueAt = last.addingTimeInterval(TimeInterval(cadence) * 86_400)
        // Calendar-based day delta to honor DST and timezone boundaries.
        let days = calendar.dateComponents([.day], from: overdueAt, to: clock()).day ?? 0
        return (max(0, days), days > 0)
    }

    public var lastTalkedLabel: String {
        guard contact != nil, let last = groupLastInteractedAt else { return "never" }
        let rel = Contact.relativeDescription(for: last, from: clock()) ?? "—"
        return "\(rel) · \(Self.shortDateFormatter.string(from: last))"
    }
}
