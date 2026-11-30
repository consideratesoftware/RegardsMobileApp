import Foundation
import Testing
@testable import Fondest

/// TF-05 slice 2: Upcoming follows the live global window and each contact's
/// own override (ARCHITECTURE.md §9, R9b). Since TF-07f the pass resolves the
/// override into the persisted row, and Upcoming shows that row; horizon,
/// time zone and day headers stay global. Each test runs the pass first.
/// Every instant is written as an ISO-8601 UTC string so the expectations do
/// not depend on the calendar code under test.
///
/// The editor-side DST tests are elsewhere:
/// `saveAllowedForSundayWindowOnSpringForwardDay` in
/// `ReminderWindowsViewModelTests` and `timeOfDayDateRoundTripAllMinutes` in
/// `ReminderWindowPersistenceTests`.
@MainActor
struct UpcomingViewModelWindowTests {

    /// Fri 2027-01-15 08:00 UTC, the shared Upcoming fixture clock.
    private static let now = UpcomingFixtures.now

    private static func utc(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    /// Weekdays 18:00 to 22:00 in UTC, the global window of the override tests.
    private static let weekdayEvenings = ReminderWindow(
        allowedDays: .weekdays,
        allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 18), end: TimeOfDay(hour: 22))],
        timezoneIdentifier: "Etc/UTC"
    )

    /// A harness whose pass has already run once at `now`.
    private static func harness(
        contacts: [Contact],
        reminders: [ScheduledReminder] = [],
        window: ReminderWindow,
        now: Date = UpcomingViewModelWindowTests.now
    ) async throws -> UpcomingHarness {
        let harness = await UpcomingHarness(
            contacts: StubContactRepository(contacts),
            reminders: reminders,
            window: window,
            clock: { now }
        )
        try await harness.scheduler.runFull()
        return harness
    }

    private static func cadenceRow(for contact: Contact, in harness: UpcomingHarness) -> UpcomingRowState? {
        harness.rows.first { $0.contactId == contact.id && $0.kind == .cadence }
    }

    @Test("A contact's own window decides its overdue row; a contact without one follows the global window")
    func overrideWindowReshapesCadenceRow() async throws {
        let saturdayMorning = ReminderWindow(
            allowedDays: .saturday,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 10), end: TimeOfDay(hour: 12))],
            timezoneIdentifier: "Etc/UTC"
        )
        let overridden = UpcomingFixtures.contact(
            systemRef: "override-a", displayName: "Override", cadenceDays: 7,
            reminderWindowOverride: saturdayMorning
        )
        let plain = UpcomingFixtures.contact(systemRef: "override-b", displayName: "Default", cadenceDays: 7)
        let harness = try await Self.harness(contacts: [overridden, plain], window: Self.weekdayEvenings)

        await harness.viewModel.load()

        #expect(Self.cadenceRow(for: overridden, in: harness)?.scheduledFor == (try Self.utc("2027-01-16T10:00:00Z")))
        #expect(Self.cadenceRow(for: plain, in: harness)?.scheduledFor == (try Self.utc("2027-01-15T18:00:00Z")))
    }

    @Test("Replacing the window drops rows outside the new horizon and shortens horizonDays")
    func updateWindowReshapesRowsAndHorizon() async throws {
        // Due in 10 days: inside a 14-day horizon, outside a 7-day one.
        let contact = UpcomingFixtures.contact(
            systemRef: "horizon", cadenceDays: 14,
            lastInteractedAt: Self.now.addingTimeInterval(-4 * 86_400)
        )
        let wide = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 14)
        let narrow = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 7)
        let harness = try await Self.harness(contacts: [contact], window: wide)
        await harness.viewModel.load()
        #expect(harness.viewModel.totalCount == 1)
        #expect(harness.viewModel.horizonDays == 14)

        await harness.viewModel.updateWindow(narrow)

        #expect(harness.viewModel.totalCount == 0)
        #expect(harness.viewModel.horizonDays == 7)
        #expect(harness.viewModel.window == narrow)
    }

    @Test("A stored override with no capacity skips only that contact's cadence row")
    func storedZeroCapacityOverrideSkipsOnlyThatContact() async throws {
        // Valid structurally (so it decodes), but quiet hours 17:00 to 23:00
        // cover the whole 18:00 to 22:00 range. Legacy data can hold this.
        let noCapacity = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 18), end: TimeOfDay(hour: 22))],
            quietHours: TimeRange(start: TimeOfDay(hour: 17), end: TimeOfDay(hour: 23)),
            timezoneIdentifier: "Etc/UTC"
        )
        #expect(noCapacity.isValid)
        #expect(ReminderEngine().nextAllowedSlot(from: Self.now, in: noCapacity) == nil)
        let stuck = UpcomingFixtures.contact(
            systemRef: "zero-override", displayName: "Stuck", cadenceDays: 7,
            reminderWindowOverride: noCapacity
        )
        let others = [
            UpcomingFixtures.contact(systemRef: "zero-other-1", displayName: "Other One", cadenceDays: 7),
            UpcomingFixtures.contact(systemRef: "zero-other-2", displayName: "Other Two", cadenceDays: 7),
        ]
        let harness = try await Self.harness(
            contacts: [stuck] + others,
            window: ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        #expect(harness.viewModel.loadState == .loaded)
        let rowContactIDs = Set(harness.viewModel.groups.flatMap(\.rows).map(\.contactId))
        #expect(rowContactIDs == Set(others.map(\.id)))
    }

    /// The override reaches `nextAllowedSlot` only. Horizon, time zone and day
    /// headers stay global (I4). The override here sits 14 hours ahead of UTC
    /// with a 30-day horizon, so any leak into those three shows up:
    /// - A is due in 10 days. The global 7-day horizon excludes it; a leaked
    ///   30-day horizon would show it.
    /// - B's slot is 01:00 Saturday in Kiritimati, which is 11:00 Friday UTC.
    ///   The row must read "11:00 am" under "Today", not "1:00 am" under
    ///   "Tomorrow".
    @Test("An override never changes the horizon, the time zone, or the day headers")
    func overrideNeverChangesHorizonTimezoneOrHeaders() async throws {
        let global = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 0), end: TimeOfDay.endOfDay)],
            timezoneIdentifier: "Etc/UTC",
            digestHorizonDays: 7
        )
        let allDayKiritimati = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 0), end: TimeOfDay.endOfDay)],
            timezoneIdentifier: "Pacific/Kiritimati",
            digestHorizonDays: 30
        )
        let earlyMorningKiritimati = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 1), end: TimeOfDay(hour: 2))],
            timezoneIdentifier: "Pacific/Kiritimati",
            digestHorizonDays: 30
        )
        let tenDaysOut = UpcomingFixtures.contact(
            systemRef: "horizon-leak", cadenceDays: 14,
            reminderWindowOverride: allDayKiritimati,
            lastInteractedAt: Self.now.addingTimeInterval(-4 * 86_400)
        )
        let inside = UpcomingFixtures.contact(
            systemRef: "zone-leak", cadenceDays: 7,
            reminderWindowOverride: earlyMorningKiritimati
        )
        // Both would show under the override's own 30-day horizon.
        let tenDaysSlot = try #require(ReminderEngine().nextAllowedSlot(
            from: Self.now.addingTimeInterval(10 * 86_400), in: allDayKiritimati, includingContainingSlot: false
        ))
        #expect(tenDaysSlot > Self.now.addingTimeInterval(8 * 86_400))
        #expect(tenDaysSlot < Self.now.addingTimeInterval(30 * 86_400))
        let harness = try await Self.harness(contacts: [tenDaysOut, inside], window: global)

        await harness.viewModel.load()

        #expect(Self.cadenceRow(for: tenDaysOut, in: harness) == nil)
        let row = try #require(Self.cadenceRow(for: inside, in: harness))
        #expect(row.scheduledFor == (try Self.utc("2027-01-15T11:00:00Z")))
        #expect(row.timeOfDayText == "11:00 am")
        #expect(row.dayHeader == "Today · Fri Jan 15")
        #expect(harness.viewModel.groups.map(\.header) == ["Today · Fri Jan 15"])
    }

    /// 2026-03-08 is the US spring-forward Sunday: 02:00 EST jumps to 03:00 EDT.
    /// 07:00 on that day is 11:00 UTC. Adding 7 hours to local midnight would
    /// give 08:00 EDT (12:00 UTC), so the wrong answer is one hour off.
    @Test("An override window on the spring-forward Sunday fires at the wall-clock time")
    func overrideOnSpringForwardDayUsesWallClock() async throws {
        let newYork = "America/New_York"
        let sundayMorning = ReminderWindow(
            allowedDays: .sunday,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 7), end: TimeOfDay(hour: 8))],
            timezoneIdentifier: newYork
        )
        let global = ReminderWindow(
            allowedDays: .weekdays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 18), end: TimeOfDay(hour: 22))],
            timezoneIdentifier: newYork
        )
        let now = try Self.utc("2026-03-08T05:30:00Z") // 00:30 EST
        let contact = UpcomingFixtures.contact(
            systemRef: "dst-override", cadenceDays: 7,
            reminderWindowOverride: sundayMorning,
            lastInteractedAt: now.addingTimeInterval(-30 * 86_400)
        )
        let harness = try await Self.harness(contacts: [contact], window: global, now: now)

        await harness.viewModel.load()

        #expect(Self.cadenceRow(for: contact, in: harness)?.scheduledFor == (try Self.utc("2026-03-08T11:00:00Z")))
    }

    /// R57 interplay: the pass folds a pending snooze into the same slot
    /// search as the cadence date, so it must use the contact's own window.
    @Test("A pending snooze lands in the contact's override window, not the global one")
    func snoozeFoldUsesOverrideWindow() async throws {
        let weekendMornings = ReminderWindow(
            allowedDays: .weekends,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 10), end: TimeOfDay(hour: 12))],
            timezoneIdentifier: "Etc/UTC"
        )
        let contact = UpcomingFixtures.contact(
            systemRef: "snooze-override", cadenceDays: 7,
            reminderWindowOverride: weekendMornings
        )
        let snooze = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: try Self.utc("2027-01-19T10:00:00Z"), // Tuesday
            osNotificationId: "snooze-override",
            snoozedUntil: try Self.utc("2027-01-19T10:00:00Z")
        )
        let harness = try await Self.harness(
            contacts: [contact],
            reminders: [snooze],
            window: ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        #expect(Self.cadenceRow(for: contact, in: harness)?.scheduledFor == (try Self.utc("2027-01-23T10:00:00Z")))
    }

    /// A pass-written cadence row with no snooze floor shows at its own
    /// `scheduledFor`. The old code ignored it and computed 18:00 from the
    /// contact's cadence.
    @Test("A plain pass row shows at its slot")
    func plainPassRowShowsAtItsSlot() async throws {
        let contact = UpcomingFixtures.contact(systemRef: "pass-row", cadenceDays: 7)
        let passRow = UpcomingFixtures.cadenceRow(for: contact, at: try Self.utc("2027-01-15T19:00:00Z"))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            reminders: [passRow],
            window: Self.weekdayEvenings
        )

        await harness.viewModel.load()

        #expect(Self.cadenceRow(for: contact, in: harness)?.scheduledFor == passRow.scheduledFor)
    }
}
