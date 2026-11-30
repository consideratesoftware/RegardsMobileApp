import Foundation

/// One consistent read of everything the reminder screens need (R10), from
/// `ReminderRepository.observeSchedule()`. The screens only read persisted
/// reminders (decision #36). Every value comes from the same transaction, so
/// a row never refers to a contact the snapshot doesn't hold.
public struct ScheduleSnapshot: Sendable, Equatable {
    /// Tracked, active contacts, ordered by `id`.
    public let contacts: [Contact]
    /// Pending and fired rows of any kind, and cancelled occasion rows, whose
    /// contact is in `contacts`, ordered by `scheduledFor`, then `id`. A
    /// cancelled occasion row keeps the fire time the pass's occasion hold
    /// reads (R69); it never notifies, and a screen must filter it out.
    public let reminders: [ScheduledReminder]
    /// The global window. Per-contact overrides travel on each `Contact`.
    public let window: ReminderWindow
    /// Every virtual-merge group, ordered by `id` (TF-10).
    public let groups: [ContactGroup]
    /// Every card with a `contactGroupId`, tracked or not, archived or not,
    /// ordered by `id`. An untracked or archived member's interactions still
    /// count toward its group's anchor (§7); an archived one counts for
    /// nothing else.
    public let groupMembers: [Contact]

    public init(
        contacts: [Contact],
        reminders: [ScheduledReminder],
        window: ReminderWindow,
        groups: [ContactGroup] = [],
        groupMembers: [Contact] = []
    ) {
        self.contacts = contacts
        self.reminders = reminders
        self.window = window
        self.groups = groups
        self.groupMembers = groupMembers
    }

    /// Face, family and anchor answers for this snapshot. Built on each
    /// access, so a caller that asks many questions keeps one copy.
    public var grouping: ContactGrouping {
        ContactGrouping(groups: groups, cards: contacts + groupMembers)
    }
}
