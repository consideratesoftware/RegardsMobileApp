import Foundation
import Testing
@testable import Regards

// The repository fakes live in Support/RepositoryFakes.swift so this file and
// MockRepositoriesTests.swift share one implementation.

@MainActor
struct UpcomingViewModelBoundaryTests {

    @Test("Same-day late occasions remain visible, but previous days do not")
    func sameDayLateOccasionsRemainVisible() async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let now = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 3,
            hour: 12
        )))
        let contact = Self.contact(systemRef: "same-day-late")
        let sameDay = ScheduledReminder(
            contactId: contact.id,
            kind: .birthday,
            scheduledFor: try #require(calendar.date(byAdding: .hour, value: -3, to: now)),
            osNotificationId: "same-day"
        )
        let previousDay = ScheduledReminder(
            contactId: contact.id,
            kind: .anniversary,
            scheduledFor: try #require(calendar.date(byAdding: .day, value: -1, to: now)),
            osNotificationId: "previous-day"
        )
        let viewModel = await Self.harness(
            contacts: [contact],
            reminders: [sameDay, previousDay],
            now: now,
            timezone: timezone
        )

        await viewModel.viewModel.load()

        let reminderIDs = Set(viewModel.rows.compactMap(\.id.reminderId))
        #expect(reminderIDs == [sameDay.id])
    }

    @Test("Cadence horizon is calendar-day based and exclusive at its end")
    func cadenceHorizonUsesHalfOpenCalendarBounds() async throws {
        try await assertCadenceBoundary(
            timezoneID: "UTC",
            now: (2026, 8, 3, 12)
        )
        try await assertCadenceBoundary(
            timezoneID: "America/Los_Angeles",
            now: (2026, 3, 1, 12)
        )
    }

    /// Upcoming derives no cadence date: a cadence contact with no
    /// persisted row has no row, and a persisted row shows at its own
    /// `scheduledFor`. The old code computed a row from the contact and
    /// ignored the persisted one.
    @Test("The persisted cadence row is the only cadence row")
    func persistedCadenceRowIsTheOnlyCadenceRow() async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let contact = Self.cadenceContact(systemRef: "persisted-cadence", slot: now.addingTimeInterval(-86_400))
        let harness = await Self.harness(contacts: [contact], reminders: [], now: now, timezone: timezone)

        await harness.viewModel.load()
        #expect(harness.viewModel.groups.isEmpty)

        let persisted = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: now.addingTimeInterval(3_600),
            osNotificationId: "persisted-cadence"
        )
        try await harness.reminders.upsert(persisted)
        await harness.viewModel.load()

        let rows = harness.rows
        #expect(rows.map(\.kind) == [.cadence])
        #expect(rows.map(\.scheduledFor) == [persisted.scheduledFor])
    }

    @Test("Blank custom-occasion labels use the Occasion fallback")
    func blankCustomOccasionUsesFallback() async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let contact = Self.contact(systemRef: "custom-occasion")
        let reminder = ScheduledReminder(
            contactId: contact.id,
            kind: .customOccasion,
            occasionLabel: "  \n  ",
            scheduledFor: now.addingTimeInterval(3_600),
            osNotificationId: "custom-occasion"
        )
        let viewModel = await Self.harness(
            contacts: [contact],
            reminders: [reminder],
            now: now,
            timezone: timezone
        )

        await viewModel.viewModel.load()

        let row = try #require(viewModel.rows.first)
        #expect(row.occasionText == "Occasion")
    }

    @Test("A configured horizon remains exclusive", arguments: [7, 30])
    func configuredHorizonIsExclusive(horizonDays: Int) async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let horizonEnd = try #require(
            calendar.date(byAdding: .day, value: horizonDays, to: now)
        )
        let contact = Self.contact(systemRef: "horizon-\(horizonDays)")
        let inside = ScheduledReminder(
            contactId: contact.id,
            kind: .birthday,
            scheduledFor: horizonEnd.addingTimeInterval(-60),
            osNotificationId: "inside-\(horizonDays)"
        )
        let boundary = ScheduledReminder(
            contactId: contact.id,
            kind: .anniversary,
            scheduledFor: horizonEnd,
            osNotificationId: "boundary-\(horizonDays)"
        )
        let viewModel = await Self.harness(
            contacts: [contact],
            reminders: [inside, boundary],
            now: now,
            timezone: timezone,
            horizonDays: horizonDays
        )

        await viewModel.viewModel.load()

        let reminderIDs = Set(viewModel.rows.compactMap(\.id.reminderId))
        #expect(reminderIDs == [inside.id])
    }

    @Test("Occasion filtering accepts fall-back folds and a spring-gap-normalized now")
    func occasionFilteringHandlesDSTTransitionInstants() async throws {
        let timezone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let fallDay = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 11,
            day: 1
        )))
        let repeatedComponents = DateComponents(hour: 1, minute: 30)
        let firstFold = try #require(calendar.nextDate(
            after: fallDay,
            matching: repeatedComponents,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        ))
        let lastFold = try #require(calendar.nextDate(
            after: fallDay,
            matching: repeatedComponents,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .last,
            direction: .forward
        ))
        let contact = Self.contact(systemRef: "dst-fold")
        let foldReminders = [firstFold, lastFold].enumerated().map { index, date in
            ScheduledReminder(
                contactId: contact.id,
                kind: .customOccasion,
                occasionLabel: "Fold \(index)",
                scheduledFor: date,
                osNotificationId: "fold-\(index)"
            )
        }
        let foldViewModel = await Self.harness(
            contacts: [contact],
            reminders: foldReminders,
            now: fallDay,
            timezone: timezone
        )

        await foldViewModel.viewModel.load()
        #expect(Set(foldViewModel.rows.compactMap(\.id.reminderId)).count == 2)

        let normalizedGapNow = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 3,
            day: 8,
            hour: 2,
            minute: 30
        )))
        let gapReminder = ScheduledReminder(
            contactId: contact.id,
            kind: .birthday,
            scheduledFor: try #require(
                calendar.date(byAdding: .day, value: 13, to: normalizedGapNow)
            ),
            osNotificationId: "spring-gap"
        )
        let gapViewModel = await Self.harness(
            contacts: [contact],
            reminders: [gapReminder],
            now: normalizedGapNow,
            timezone: timezone
        )

        await gapViewModel.viewModel.load()
        #expect(gapViewModel.rows.first?.id.reminderId == gapReminder.id)
    }

    private func assertCadenceBoundary(
        timezoneID: String,
        now: (year: Int, month: Int, day: Int, hour: Int)
    ) async throws {
        let timezone = try #require(TimeZone(identifier: timezoneID))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let nowDate = try #require(calendar.date(from: DateComponents(
            year: now.year,
            month: now.month,
            day: now.day,
            hour: now.hour
        )))
        let horizonEnd = try #require(calendar.date(byAdding: .day, value: 14, to: nowDate))
        let insideSlot = try #require(calendar.date(byAdding: .day, value: -1, to: horizonEnd))
        let inside = Self.cadenceContact(systemRef: "inside-\(timezoneID)", slot: insideSlot)
        let boundary = Self.cadenceContact(systemRef: "boundary-\(timezoneID)", slot: horizonEnd)
        let window = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [
                TimeRange(
                    start: TimeOfDay(hour: now.hour),
                    end: TimeOfDay(hour: now.hour + 1)
                ),
            ],
            timezoneIdentifier: timezone.identifier
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([inside, boundary]),
            window: window,
            clock: { nowDate }
        )
        try await harness.scheduler.runFull()

        await harness.viewModel.load()

        let contactIDs = Set(harness.rows.map(\.contactId))
        #expect(contactIDs.contains(inside.id))
        #expect(!contactIDs.contains(boundary.id))
    }

    private static func contact(systemRef: String) -> Contact {
        Contact(
            systemContactRef: systemRef,
            displayName: "Boundary Contact",
            tracked: true,
            preferredChannel: .phoneCall,
            preferredChannelValue: "+14155550199"
        )
    }

    private static func cadenceContact(systemRef: String, slot: Date) -> Contact {
        Contact(
            systemContactRef: systemRef,
            displayName: "Cadence Boundary",
            tracked: true,
            cadenceDays: 1,
            preferredChannel: .phoneCall,
            preferredChannelValue: "+14155550199",
            lastInteractedAt: slot.addingTimeInterval(-86_400)
        )
    }

    private static func harness(
        contacts: [Contact],
        reminders: [ScheduledReminder],
        now: Date,
        timezone: TimeZone,
        horizonDays: Int = ReminderWindow.defaultDigestHorizonDays
    ) async -> UpcomingHarness {
        await harness(contacts: contacts, reminders: reminders, clock: { now }, timezone: timezone,
                      horizonDays: horizonDays)
    }

    private static func harness(
        contacts: [Contact],
        reminders: [ScheduledReminder],
        clock: @escaping @Sendable () -> Date,
        timezone: TimeZone,
        horizonDays: Int = ReminderWindow.defaultDigestHorizonDays
    ) async -> UpcomingHarness {
        let window = ReminderWindow(
            allowedDays: .weekdays,
            allowedTimeRanges: [
                TimeRange(start: TimeOfDay(hour: 12), end: TimeOfDay(hour: 13)),
                TimeRange(start: TimeOfDay(hour: 18), end: TimeOfDay(hour: 22)),
            ],
            quietHours: TimeRange(
                start: TimeOfDay(hour: 22, minute: 30),
                end: TimeOfDay(hour: 7, minute: 30)
            ),
            timezoneIdentifier: timezone.identifier,
            digestHorizonDays: horizonDays
        )
        return await UpcomingHarness(
            contacts: StubContactRepository(contacts),
            reminders: reminders,
            window: window,
            clock: clock
        )
    }
}

// An extension only to keep the struct body under `type_body_length`.
extension UpcomingViewModelBoundaryTests {

    /// §9 contract 4: a same-day occasion stays actionable for the rest of
    /// its local day after it fires, and leaves when that day ends. The old
    /// code read `fetchAllPending()`, so the fired row was gone at 14:00.
    @Test("A fired same-day occasion stays until its day ends")
    func firedSameDayOccasionStaysUntilItsDayEnds() async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let nineAM = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 9)))
        let clock = MutableClock(nineAM.addingTimeInterval(5 * 3_600))
        let contact = Self.contact(systemRef: "fired-same-day")
        let fired = ScheduledReminder(
            contactId: contact.id,
            kind: .birthday,
            scheduledFor: nineAM,
            osNotificationId: "fired-same-day",
            state: .fired
        )
        let harness = await Self.harness(contacts: [contact], reminders: [fired], clock: clock.now,
                                         timezone: timezone)

        await harness.viewModel.load()
        #expect(harness.viewModel.groups.map { $0.header.hasPrefix("Today") } == [true])
        #expect(harness.rows.compactMap(\.id.reminderId) == [fired.id])

        clock.advance(by: 10 * 3_600)
        await harness.viewModel.load()
        #expect(harness.viewModel.groups.isEmpty)
    }

    /// A cadence reminder that fired on an earlier day is not sent again
    /// (§9 "Notification fired"), so Upcoming shows no row for it, and the
    /// contact stays in Overdue. The old code computed a row at the next slot.
    @Test("A cadence row fired on an earlier day leaves Upcoming")
    func cadenceRowFiredOnAnEarlierDayLeavesUpcoming() async throws {
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        // A Wednesday, inside the window's 12:00 range.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 5, hour: 12)))
        let yesterdaySlot = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        let contact = Self.cadenceContact(systemRef: "fired-yesterday", slot: yesterdaySlot)
        let fired = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: yesterdaySlot,
            osNotificationId: "fired-yesterday",
            state: .fired,
            firedCycle: yesterdaySlot
        )
        let harness = await Self.harness(contacts: [contact], reminders: [fired], now: now, timezone: timezone)
        try await harness.scheduler.runFull()

        await harness.viewModel.load()
        #expect(harness.viewModel.groups.isEmpty)

        let overdue = OverdueViewModel(
            contacts: harness.contacts,
            reminders: harness.reminders,
            scheduler: harness.scheduler,
            clock: { now },
            calendar: calendar
        )
        await overdue.load()
        #expect(overdue.rows.map(\.contactId) == [contact.id])
    }
}
