import Foundation
import Observation

/// Live editor state for the global reminder window and a single contact's
/// override (ARCHITECTURE.md §9, §10 screen 9).
///
/// **What a saved window guarantees.** Every window this type writes passes
/// `validate()`, has no overlapping allowed ranges, has a quiet-hours start
/// that differs from its end, and can fire at least once
/// (`ReminderEngine.nextAllowedSlot` from now is non-nil). All
/// of it is checked in `save()` and nowhere else: `validate()` also runs when
/// stored data decodes, so a stricter rule there would make already-stored
/// windows fail at launch. A failed check writes nothing and sets
/// `validationMessage`.
///
/// **Timezone.** This editor never changes a timezone: a global save writes
/// back the zone it loaded, and an override copies the global zone, occasion
/// time, and horizon at save time. R55's ruling depends on that: the
/// scheduler calendar built from the launch window cannot go stale because of
/// an edit made here.
@MainActor @Observable
public final class ReminderWindowsViewModel {

    public enum Target: Equatable, Sendable {
        case global
        case contact(UUID)
    }

    public static let horizonChoices = [7, 14, 30]
    static let newRange = TimeRange(start: TimeOfDay(hour: 9), end: TimeOfDay(hour: 10))
    static let defaultQuietHours = TimeRange(start: TimeOfDay(hour: 22, minute: 30),
                                             end: TimeOfDay(hour: 7, minute: 30))

    public let target: Target

    /// Edits land here and nowhere else until `save()` succeeds. Changing the
    /// draft clears a stale inline message.
    public var draft: Draft {
        didSet {
            if draft != oldValue { validationMessage = nil }
        }
    }

    /// The one inline message slot: validation refusals and save failures.
    /// `nil` after a save means the repository changed.
    public private(set) var validationMessage: String?
    /// Counts refusals so the screen can announce a repeat of the same message.
    public private(set) var failureCount = 0
    public private(set) var isSaving = false
    /// Reschedules started through `onSaved`, so the screen can tell
    /// VoiceOver "Saving" once per pass (a refusal starts none).
    public private(set) var reschedulesStarted = 0
    /// The Save button's label: text only, no spinner.
    public var saveButtonTitle: String { isSaving ? "Saving\u{2026}" : "Save" }
    public private(set) var timezoneIdentifier = TimeZone.current.identifier
    /// The loaded zone's name for display ("Pacific Time"), never the raw
    /// identifier.
    public var timezoneName: String {
        TimeZone(identifier: timezoneIdentifier)?.localizedName(for: .generic, locale: .current)
            ?? timezoneIdentifier
    }
    /// Set when the target is a contact: used for the screen header.
    public private(set) var contactName: String?
    /// True while the contact has a stored override that "Use default
    /// window" can clear.
    public private(set) var hasStoredOverride = false
    private(set) var loadState: RegardsLoadState = .loading
    private(set) var loadFailureMessage = ReminderWindowsViewModel.loadFailureText

    private let window: any ReminderWindowRepository
    private let contacts: any ContactRepository
    /// The clock `save()` probes capacity with. The screen reads the same one
    /// for its "now" marker, so both agree.
    let clock: () -> Date
    private let onSaved: @MainActor (ReminderWindow) async -> Bool
    private let entitlement: EntitlementStore?
    @ObservationIgnored private var loadedDraft: Draft?
    /// A write landed but its reschedule didn't (`onSaved` returned false or
    /// a reset couldn't re-read the global window). The next Save reruns it.
    @ObservationIgnored private var rescheduleOwed = false
    /// The newest global window read. Display only: never written, never
    /// passed to `onSaved`.
    @ObservationIgnored private var lastReadGlobal = ReminderWindow.defaultV1()
    @ObservationIgnored private var rememberedQuietHours = ReminderWindowsViewModel.defaultQuietHours

    /// `onSaved` is deliberately undefaulted: it is how a saved window reaches
    /// SchedulingPass and, for a global save, `UpcomingViewModel.updateWindow`.
    /// A defaulted no-op is how an editor ends up saving a window nothing
    /// reschedules. It runs after every save that writes (an unchanged
    /// draft with no stored override writes nothing and skips it, unless a
    /// reset's reschedule is still owed), and after an override reset with
    /// the global window the contact now follows. It returns whether
    /// reminders were rescheduled; `false` keeps the editor open with
    /// `notRescheduledMessage`, since the write itself landed.
    /// `entitlement` nil gives no lock (TF-14). Not `public`:
    /// `EntitlementStore` is internal.
    init(target: Target,
         window: any ReminderWindowRepository,
         contacts: any ContactRepository,
         clock: @escaping () -> Date = { Date() },
         entitlement: EntitlementStore? = nil,
         onSaved: @escaping @MainActor (ReminderWindow) async -> Bool) {
        self.target = target
        self.entitlement = entitlement
        self.window = window
        self.contacts = contacts
        self.clock = clock
        self.onSaved = onSaved
        let seed = ReminderWindow.defaultV1()
        self.draft = Draft(seed)
    }

    // MARK: - Load

    public func load() async {
        loadState = .loading
        do {
            let global = try await window.fetchGlobal()
            lastReadGlobal = global
            timezoneIdentifier = global.timezoneIdentifier
            switch target {
            case .global:
                draft = Draft(global)
            case .contact(let id):
                guard let contact = try await contacts.fetch(id: id), contact.archivedAt == nil else {
                    loadFailureMessage = "This contact is no longer available."
                    loadState = .failed
                    return
                }
                contactName = contact.displayName
                hasStoredOverride = contact.reminderWindowOverride != nil
                draft = Draft(contact.reminderWindowOverride ?? global)
            }
            loadedDraft = draft
            if let quiet = draft.quietHours { rememberedQuietHours = quiet }
            validationMessage = nil
            loadState = .loaded
        } catch {
            loadFailureMessage = Self.loadFailureText
            loadState = .failed
        }
    }

    // MARK: - Editing

    public func isDayAllowed(_ day: DayOfWeekMask) -> Bool {
        draft.allowedDays.contains(day)
    }

    public func toggleDay(_ day: DayOfWeekMask) {
        draft.allowedDays.formSymmetricDifference(day)
    }

    /// Appends `nextNewRange`: 09:00 to 10:00 when there is no range, otherwise
    /// one hour starting at the latest existing end (clamped to 23:59). It
    /// starts where the latest range ends, so it never overlaps. Does nothing
    /// when `canAddRange` is false.
    ///
    /// Returns what the screen speaks, because VoiceOver gets no other
    /// feedback that a range appeared at the bottom of the list: "Range 2
    /// added, 10:00 PM to 11:00 PM" (times in the locale's format).
    @discardableResult
    public func addRange() -> String? {
        guard let range = nextNewRange else { return nil }
        draft.allowedTimeRanges.append(range)
        return "Range \(draft.allowedTimeRanges.count) added, "
            + "\(range.start.displayLabel) to \(range.end.displayLabel)"
    }

    /// The range "+ Add range" adds: the hour after the latest end among the
    /// current ranges, clamped to the last minute of the day. `nil` when the
    /// latest range already ends at 23:59, so nothing fits after it.
    public var nextNewRange: TimeRange? {
        guard let latestEnd = draft.allowedTimeRanges.map(\.end).max() else { return Self.newRange }
        let lastMinute = TimeOfDay.endOfDay.minutesSinceMidnight
        guard latestEnd.minutesSinceMidnight < lastMinute else { return nil }
        let end = min(latestEnd.minutesSinceMidnight + 60, lastMinute)
        return TimeRange(start: latestEnd, end: TimeOfDay(minutesSinceMidnight: end))
    }

    public var canAddRange: Bool { nextNewRange != nil }

    /// Spoken as the disabled "Add range" button's hint. Computed, not stored,
    /// so the time follows the locale's format ("11:59 PM", or "23:59" in a
    /// 24-hour locale).
    public static var addRangeUnavailableReason: String {
        addRangeUnavailableReason(locale: .autoupdatingCurrent)
    }

    /// `addRangeUnavailableReason` in a given locale, so a test can pin en_GB
    /// ("23:59") and en_US ("11:59 PM").
    static func addRangeUnavailableReason(locale: Locale) -> String {
        "The last range already ends at \(TimeOfDay.endOfDay.displayLabel(locale: locale)), "
            + "so there's no time left after it."
    }

    public var canRemoveRange: Bool { draft.allowedTimeRanges.count > 1 }

    /// Returns what the screen speaks: the removed row's Remove button
    /// disappears with it, taking VoiceOver focus along, so say what happened
    /// and how many ranges remain: "Range 2 removed. 1 range left."
    @discardableResult
    public func removeRange(at index: Int) -> String? {
        guard canRemoveRange, draft.allowedTimeRanges.indices.contains(index) else { return nil }
        draft.allowedTimeRanges.remove(at: index)
        let remaining = draft.allowedTimeRanges.count
        return "Range \(index + 1) removed. \(remaining) \(remaining == 1 ? "range" : "ranges") left."
    }

    public func setRange(at index: Int, start: TimeOfDay? = nil, end: TimeOfDay? = nil) {
        guard draft.allowedTimeRanges.indices.contains(index) else { return }
        let old = draft.allowedTimeRanges[index]
        draft.allowedTimeRanges[index] = TimeRange(start: start ?? old.start, end: end ?? old.end)
    }

    public var quietHoursEnabled: Bool {
        get { draft.quietHours != nil }
        set {
            if newValue {
                draft.quietHours = draft.quietHours ?? rememberedQuietHours
            } else {
                if let quiet = draft.quietHours { rememberedQuietHours = quiet }
                draft.quietHours = nil
            }
        }
    }

    public func setQuietHours(start: TimeOfDay? = nil, end: TimeOfDay? = nil) {
        let old = draft.quietHours ?? rememberedQuietHours
        let updated = TimeRange(start: start ?? old.start, end: end ?? old.end)
        draft.quietHours = updated
        rememberedQuietHours = updated
    }

    // MARK: - Save

    /// Checks I1 once, writes, then reschedules through `onSaved`. Returns
    /// whether the editor can close: past the guard, `true` exactly when
    /// `validationMessage` is nil afterwards, and every `false` goes through
    /// `fail`.
    @discardableResult
    public func save() async -> Bool {
        // While locked it writes nothing and opens the paywall, which keeps
        // the draft: the trial can end while the editor is open.
        guard loadState == .loaded, !isSaving, entitlement?.allowsChange() ?? true else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            // A contact on the default window who saves without editing
            // stays on the default: no override is created. Compared with the
            // draft as loaded, not today's global window, which may have
            // changed while the editor was open.
            if case .contact = target, !hasStoredOverride, draft == loadedDraft {
                // After a reset whose reschedule failed, Save retries it with
                // the default window the contact now follows. This path never
                // writes an override.
                if rescheduleOwed, !(await followGlobalAndReschedule()) {
                    fail(Self.notRescheduledMessage)
                    return false
                }
                validationMessage = nil
                return true
            }
            // An override copies the latest global window's zone, occasion
            // time, and horizon. A global save writes back the zone this
            // editor loaded and displayed.
            let global = try await window.fetchGlobal()
            let candidate = makeWindow(global: global)
            if let refusal = refusal(for: candidate) {
                fail(refusal)
                return false
            }
            switch target {
            case .global:
                try await window.saveGlobal(candidate)
            case .contact(let id):
                guard try await contacts.updateReminderWindowOverride(id: id, window: candidate) else {
                    fail("This contact is no longer available, so the window wasn't saved.")
                    return false
                }
                hasStoredOverride = true
            }
            reschedulesStarted += 1
            guard await onSaved(candidate) else {
                rescheduleOwed = true
                fail(Self.notRescheduledMessage)
                return false
            }
            rescheduleOwed = false
            validationMessage = nil
            return true
        } catch {
            fail(Self.saveFailureMessage)
            return false
        }
    }

    /// Clears the contact's override so they follow the global window again,
    /// shows that window in the draft, and reschedules through `onSaved`.
    /// Returns whether the editor can close, with `save()`'s invariant.
    @discardableResult
    public func resetToDefault() async -> Bool {
        guard case .contact(let id) = target, loadState == .loaded, !isSaving,
              entitlement?.allowsChange() ?? true else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            guard try await contacts.updateReminderWindowOverride(id: id, window: nil) else {
                fail("This contact is no longer available.")
                return false
            }
            hasStoredOverride = false
            guard await followGlobalAndReschedule() else {
                fail(Self.notRescheduledMessage)
                return false
            }
            validationMessage = nil
            return true
        } catch {
            fail("Couldn't switch back to the default window. Try again.")
            return false
        }
    }

    /// After an override is cleared: shows the global window, or the last one
    /// read if the re-read fails, and reschedules with it. Shared by
    /// `resetToDefault()` and the Save that retries a failed one. Returns
    /// whether reminders were rescheduled; on `false` the reschedule stays
    /// owed.
    private func followGlobalAndReschedule() async -> Bool {
        // `try?`: the override is already cleared, so a failed read is the
        // same "not rescheduled" outcome; the next foreground `runFull()`
        // catches up.
        let global = try? await window.fetchGlobal()
        lastReadGlobal = global ?? lastReadGlobal
        // The override is already cleared, so the form shows the default
        // window even when the re-read failed. Edits made before the reset
        // are dropped: the user chose "Use default window".
        draft = Draft(lastReadGlobal)
        loadedDraft = draft
        guard let global else {
            rescheduleOwed = true
            return false
        }
        reschedulesStarted += 1
        let rescheduled = await onSaved(global)
        rescheduleOwed = !rescheduled
        return rescheduled
    }

    // MARK: - Validation

    /// A global save keeps the zone loaded with the draft. An override takes
    /// the latest global window's zone, occasion time, and horizon.
    private func makeWindow(global: ReminderWindow) -> ReminderWindow {
        switch target {
        case .global:
            return ReminderWindow(
                allowedDays: draft.allowedDays,
                allowedTimeRanges: draft.allowedTimeRanges,
                quietHours: draft.quietHours,
                timezoneIdentifier: timezoneIdentifier,
                occasionTime: draft.occasionTime,
                digestHorizonDays: draft.digestHorizonDays
            )
        case .contact:
            return ReminderWindow(
                allowedDays: draft.allowedDays,
                allowedTimeRanges: draft.allowedTimeRanges,
                quietHours: draft.quietHours,
                timezoneIdentifier: global.timezoneIdentifier,
                occasionTime: global.occasionTime,
                digestHorizonDays: global.digestHorizonDays
            )
        }
    }

    private func refusal(for candidate: ReminderWindow) -> String? {
        do {
            try candidate.validate()
        } catch let error as ReminderWindow.ValidationError {
            return Self.message(for: error)
        } catch {
            return Self.invalidWindowMessage
        }
        if Self.hasOverlap(candidate.allowedTimeRanges) {
            return "Time ranges can't overlap. Move one so it starts after the other ends."
        }
        if let quiet = candidate.quietHours, quiet.start == quiet.end {
            return "Quiet hours need a start and an end that differ."
        }
        // Past `validate()`, only quiet hours can leave a window with no
        // capacity: without them every valid range yields a slot on some day.
        if !canFire(candidate) {
            return "Quiet hours cover every allowed time, so no reminder could ever fire. "
                + "Shorten the quiet hours or add a time range."
        }
        return nil
    }

    /// One probe is enough: the engine's 15-day search reaches the next
    /// occurrence after a DST gap empties a single day's slot (R62), so nil
    /// means the window can never fire.
    private func canFire(_ candidate: ReminderWindow) -> Bool {
        ReminderEngine().nextAllowedSlot(from: clock(), in: candidate) != nil
    }

    private static func message(for error: ReminderWindow.ValidationError) -> String {
        switch error {
        case .noAllowedDays:
            return "Pick at least one day."
        case .noAllowedTimeRanges:
            return "Add at least one time range."
        case .zeroLengthRange:
            return "A time range can't start and end at the same time."
        case .wrappingAllowedRange:
            return "A time range has to end later the same day. "
                + "Only quiet hours can run past midnight."
        case .invalidTimezoneIdentifier, .invalidDigestHorizonDays:
            return invalidWindowMessage
        }
    }

    /// Touching ranges (one ends where the next starts) are fine.
    private static func hasOverlap(_ ranges: [TimeRange]) -> Bool {
        let sorted = ranges.sorted { $0.start < $1.start }
        return zip(sorted, sorted.dropFirst()).contains { $1.start < $0.end }
    }

    private static let invalidWindowMessage = "This window isn't valid."
    private static let saveFailureMessage = "Couldn't save your reminder window. Try again."
    static let notRescheduledMessage =
        "Saved, but reminders couldn't update. They'll refresh next time you open Regards."
    private static let loadFailureText = "Couldn't load your reminder window."

    private func fail(_ message: String) {
        validationMessage = message
        failureCount += 1
    }
}

// Outside the class body only to keep it under SwiftLint's type_body_length.
extension ReminderWindowsViewModel {
    /// The fields the editor changes. Timezone is deliberately absent.
    public struct Draft: Equatable, Sendable {
        public var allowedDays: DayOfWeekMask
        public var allowedTimeRanges: [TimeRange]
        public var quietHours: TimeRange?
        public var occasionTime: TimeOfDay
        public var digestHorizonDays: Int

        public init(allowedDays: DayOfWeekMask,
                    allowedTimeRanges: [TimeRange],
                    quietHours: TimeRange?,
                    occasionTime: TimeOfDay,
                    digestHorizonDays: Int) {
            self.allowedDays = allowedDays
            self.allowedTimeRanges = allowedTimeRanges
            self.quietHours = quietHours
            self.occasionTime = occasionTime
            self.digestHorizonDays = digestHorizonDays
        }

        init(_ window: ReminderWindow) {
            self.init(allowedDays: window.allowedDays,
                      allowedTimeRanges: window.allowedTimeRanges,
                      quietHours: window.quietHours,
                      occasionTime: window.occasionTime,
                      digestHorizonDays: window.digestHorizonDays)
        }
    }
}
