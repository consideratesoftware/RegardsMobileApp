import Foundation
@testable import Regards

/// Shared fixtures for the Upcoming suites.
///
/// `UpcomingViewModelStateTests` and `UpcomingViewModelDuplicateRowTests` are
/// one suite split for the type-body-length limit, so their contacts, clock,
/// and windows live here rather than being duplicated across both files.
enum UpcomingFixtures {

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static var utc: TimeZone {
        TimeZone(secondsFromGMT: 0) ?? .gmt
    }

    /// The month and day `offset` days after `now`, in UTC, for an
    /// occasion the pass schedules.
    static func monthDay(daysAfterNow offset: Int) -> MonthDay? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
        let parts = calendar.dateComponents([.month, .day], from: day)
        return MonthDay.make(month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// The contact's persisted cadence row at `scheduledFor`, at the id the
    /// pass writes, for a test that seeds the row instead of running the pass.
    static func cadenceRow(
        for contact: Contact,
        at scheduledFor: Date,
        state: ReminderState = .pending
    ) -> ScheduledReminder {
        ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: scheduledFor,
            osNotificationId: "contact-\(contact.id.uuidString)-cadence",
            state: state
        )
    }

    static func contact(
        systemRef: String,
        displayName: String = "State Contact",
        tracked: Bool = true,
        cadenceDays: Int? = nil,
        reminderWindowOverride: ReminderWindow? = nil,
        lastInteractedAt: Date? = nil
    ) -> Contact {
        Contact(
            systemContactRef: systemRef,
            displayName: displayName,
            tracked: tracked,
            cadenceDays: cadenceDays,
            preferredChannel: .phoneCall,
            preferredChannelValue: "+14155550199",
            reminderWindowOverride: reminderWindowOverride,
            lastInteractedAt: lastInteractedAt ?? now.addingTimeInterval(-30 * 86_400)
        )
    }
}

/// An Upcoming view model and a `SchedulingPass` over one serving
/// `StubReminderRepository`, all on the same `window`: the stub's snapshot,
/// the pass's window repository and the view model's display window. A test
/// that needs a cadence row runs the pass (`scheduler.runFull()`, a snooze, or
/// the action under test) or seeds the persisted row.
@MainActor
struct UpcomingHarness {
    let contacts: StubContactRepository
    let reminders: StubReminderRepository
    let scheduler: SchedulingPass
    let viewModel: UpcomingViewModel

    init(
        contacts: StubContactRepository,
        reminders seeded: [ScheduledReminder] = [],
        failure: RepositoryFakeFailure? = nil,
        interactions: any InteractionRepository = StubInteractionRepository(),
        window: ReminderWindow,
        occasions: @escaping @Sendable ([Contact]) async -> [ContactOccasion] = { _ in [] },
        clock: @escaping @Sendable () -> Date = { UpcomingFixtures.now }
    ) async {
        let windowRepository = FixedReminderWindowRepository()
        // `try?`: this fake's `saveGlobal` never throws.
        try? await windowRepository.saveGlobal(window)
        let reminders = StubReminderRepository(seeded, failure: failure, schedule: contacts, window: window)
        let scheduler = SchedulingPass(
            reminders: reminders,
            contacts: contacts,
            interactions: interactions,
            window: windowRepository,
            occasions: occasions,
            clock: clock
        )
        self.contacts = contacts
        self.reminders = reminders
        self.scheduler = scheduler
        self.viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: scheduler,
            window: window,
            clock: clock
        )
    }

    var rows: [UpcomingRowState] { viewModel.groups.flatMap(\.rows) }
}

extension ReminderWindow {
    /// A window that always has capacity, so cadence rows are never dropped
    /// for window reasons in tests that are about something else.
    /// `digestHorizonDays` defaults to the production default; pass a
    /// shorter one to push a *future* cadence row (e.g. the fresh reminder
    /// `markCaughtUp` computes for a contact's next cadence date) outside
    /// the horizon on purpose.
    static func allDayEveryDay(
        timezone: TimeZone,
        digestHorizonDays: Int = ReminderWindow.defaultDigestHorizonDays
    ) -> ReminderWindow {
        ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [
                TimeRange(start: TimeOfDay(hour: 0), end: TimeOfDay.endOfDay),
            ],
            timezoneIdentifier: timezone.identifier,
            digestHorizonDays: digestHorizonDays
        )
    }
}
