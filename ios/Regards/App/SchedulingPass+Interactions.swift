import Foundation

// In its own file only to keep SchedulingPass.swift under `file_length`.
extension SchedulingPass {
    /// What the user did, for `recordInteraction`: Caught up from a screen
    /// or from a notification, or "Log other channel…" through `channel`.
    public enum Interaction: Sendable, Equatable {
        case caughtUp
        case caughtUpFromNotification
        case other(Channel)
        /// The user opened `Channel` from a row or Contact Detail and iOS
        /// reported it opened. Logged as `.reminderTap`.
        case opened(Channel)
    }

    /// The next cadence reminder for Contact Detail (TF-07g, R11): the canonical cadence row's
    /// `scheduledFor` from one snapshot, only while that row is pending and still ahead of `clock()`.
    /// So it never returns a fired row (a spent snooze stays on its fired row, §9), a due pending row
    /// the next run will mark fired, a cancelled row, or a stray non-canonical row. Nil when the
    /// contact has none, as for zero capacity. A read only, so it takes no lock, like `pendingSnoozeDate`.
    public func nextReminderDate(contactId: UUID) async throws -> Date? {
        let now = clock()
        let id = Self.reminderID(contactId: contactId, kind: .cadence)
        return try await reminders.fetchSchedule().reminders
            .first { $0.id == id && $0.state == .pending && $0.scheduledFor > now }?
            .scheduledFor
    }
}
