import Foundation
import Testing
@testable import Regards

/// "Mark caught up" persistence and cross-screen live updates for
/// `UpcomingViewModel` (ARCHITECTURE.md §14 PR22). The boundary/duplicate/
/// state suites own the row rule; this file owns the async action and
/// `observeSchedule()` behavior. Each test gets its cadence row from the pass
/// (`runFull()`, a snooze, or the action under test).
@MainActor
struct UpcomingViewModelActionTests {

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func contact(
        id: UUID = UUID(),
        cadenceDays: Int = 7,
        lastInteractedAt: Date
    ) -> Contact {
        Contact(
            id: id,
            systemContactRef: "sys-\(id.uuidString)",
            displayName: "Leia Organa",
            tracked: true,
            cadenceDays: cadenceDays,
            priorityTier: .close,
            preferredChannel: .whatsapp,
            preferredChannelValue: "+14155550140",
            lastInteractedAt: lastInteractedAt
        )
    }

    @Test("Caught up removes every row for the contact instantly and persists the interaction")
    func markCaughtUpRemovesRowsAndPersists() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        // A 5-day horizon, deliberately shorter than the 7-day default
        // cadence: `markCaughtUp` reloads on success (see its doc comment),
        // and that reload legitimately shows the *new* cadence row the pass
        // writes at now + 7d for this contact — a real future reminder,
        // not stale state. A horizon that excludes it is what makes "caught
        // up empties this list" true here; the default 14-day horizon would
        // not empty it, correctly.
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5)
        let harness = await UpcomingHarness(
            contacts: contacts, interactions: interactions, window: window, clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        #expect(viewModel.totalCount == 1)

        await viewModel.markCaughtUp(contactId: contact.id)

        #expect(viewModel.totalCount == 0)
        #expect(viewModel.groups.isEmpty)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == Self.now)
    }

    /// Discriminates the occasion-preservation fix from the pre-fix filter
    /// it replaced. This is the only test here with a real occasion row in
    /// front of `markCaughtUp`, so the two filter shapes
    /// (`!($0.contactId == contactId && $0.kind == .cadence)`, the fix, and
    /// the older `$0.contactId != contactId`) actually diverge. Reverting to
    /// the old filter drops the birthday row too.
    @Test("Caught up removes only the contact's cadence row, leaving a same-contact occasion row in place")
    func markCaughtUpPreservesOccasionRowRemovesOnlyCadence() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        // Today at the 09:00 occasion time, an hour out. Contract 6 moves the
        // overdue cadence row to tomorrow.
        let birthday = try #require(UpcomingFixtures.monthDay(daysAfterNow: 0))
        // A 5-day horizon — see `markCaughtUpRemovesRowsAndPersists`'
        // sibling comment: the new cadence row the pass writes at now + 7d
        // must fall outside the horizon for "only the birthday row remains".
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5)
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: window,
            occasions: { contacts in
                contacts.map { ContactOccasion(contactId: $0.id, kind: .birthday, monthDay: birthday) }
            },
            clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        // Two rows pre-action for this one contact: the birthday an hour
        // out and the cadence row tomorrow.
        #expect(viewModel.totalCount == 2)

        await viewModel.markCaughtUp(contactId: contact.id)

        let remaining = viewModel.groups.flatMap(\.rows)
        #expect(remaining.count == 1)
        #expect(remaining.first?.kind == .birthday)
        #expect(viewModel.totalCount == 1)
    }

    @Test("A failing caught-up write reloads to restore the true state")
    func markCaughtUpFailureReloads() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository([contact])
        let harness = await UpcomingHarness(
            contacts: contacts,
            interactions: StubInteractionRepository.failing(),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc),
            clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        #expect(viewModel.totalCount == 1)

        await viewModel.markCaughtUp(contactId: contact.id)

        #expect(viewModel.totalCount == 1)
    }

    /// Contact Detail's Caught up goes through `SchedulingPass
    /// .recordInteraction` on the shared scheduler, a different reference
    /// from this view model. Its row writes reach Upcoming through
    /// `observeSchedule()`, with no `load()`.
    @Test("A write on the same repository through a different reference is reflected live")
    func liveUpdateReflectsWriteFromAnotherReference() async throws {
        // A horizon *shorter* than the cadence, deliberately: the caught-up
        // writes the next cadence row at now + 7d, and a 5-day horizon puts
        // it outside, so the write's effect is "the row leaves Upcoming".
        let window = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 0), end: TimeOfDay.endOfDay)],
            timezoneIdentifier: UpcomingFixtures.utc.identifier,
            digestHorizonDays: 5
        )
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: window, clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        // Pre-write: 3 days overdue, so the row fired today.
        #expect(viewModel.totalCount == 1)

        try await harness.scheduler.recordInteraction(contactId: contact.id, .caughtUp)

        // The write reaches Upcoming through the subscriber Task, not a call
        // this test awaits — `waitUntil` yields cooperatively until it drains
        // rather than sleeping a fixed delay.
        let sawZero = await waitUntil { viewModel.totalCount == 0 }
        #expect(sawZero)
    }

    // MARK: - Snooze
    //
    // Upcoming has no Snooze control of its own (§10: its swipe actions are
    // "Reach out now" / "Mark caught up") — these tests cover the *read*
    // side: a snooze written from Overdue or Contact Detail through the same
    // `ReminderRepository` must change what this screen shows.

    /// `UpcomingFixtures.now` is exactly 08:00:00 UTC (2027-01-15). Anchoring
    /// the allowed range's start to that same hour keeps `nextAllowedSlot`'s
    /// slot-start snapping from shifting the asserted dates by up to a day —
    /// with an allowed range starting at midnight instead, a snooze floor
    /// that lands mid-day snaps *forward to the next day's slot start*, not
    /// to the floor's own day. Anchoring lets these tests assert exact date
    /// equality instead of a same-day check.
    static func eightAMWindow(digestHorizonDays: Int = ReminderWindow.defaultDigestHorizonDays) -> ReminderWindow {
        ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 8), end: TimeOfDay.endOfDay)],
            timezoneIdentifier: UpcomingFixtures.utc.identifier,
            digestHorizonDays: digestHorizonDays
        )
    }

    @Test("A snoozed contact's row shows the persisted snooze slot")
    func snoozedRowUsesPersistedDate() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: Self.eightAMWindow(), clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        let beforeRow = try #require(viewModel.groups.flatMap(\.rows).first)
        // 3 days overdue (10 days since contact, cadence 7): the immediate
        // slot is `now` itself.
        #expect(beforeRow.scheduledFor == Self.now)

        try await harness.scheduler.snooze(contactId: contact.id)
        await viewModel.load()

        let afterRow = try #require(viewModel.groups.flatMap(\.rows).first)
        #expect(afterRow.scheduledFor == Self.now.addingTimeInterval(7 * 86_400))
    }

    @Test("A snoozed row leaves a horizon shorter than the snooze and returns once the horizon reaches it")
    func snoozedRowLeavesAndReturnsWithTighterHorizon() async throws {
        // Horizon shorter than the cadence, deliberately: with the default
        // 14-day horizon, a "now + 7d" snoozed row would stay visible the
        // whole time, which wouldn't exercise "leaves and returns" at all.
        let window = Self.eightAMWindow(digestHorizonDays: 5)
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let clock = MutableClock(Self.now)
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: window, clock: clock.now
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()
        #expect(viewModel.totalCount == 1)

        try await harness.scheduler.snooze(contactId: contact.id) // now + 7d, outside the 5-day horizon
        await viewModel.load()
        #expect(viewModel.totalCount == 0)

        // 3 days on, the 5-day horizon reaches the snoozed slot. (Once that
        // slot's day has passed, the row has fired on an earlier day and
        // leaves Upcoming: `cadenceRowFiredOnAnEarlierDayLeavesUpcoming`.)
        clock.advance(by: 3 * 86_400)
        await viewModel.load()
        #expect(viewModel.totalCount == 1)
        #expect(viewModel.groups.flatMap(\.rows).first?.scheduledFor == Self.now.addingTimeInterval(7 * 86_400))
    }

    /// At the exact instant the snooze slot arrives, the row is due today
    /// and inside the horizon, so it is back in view.
    @Test("A snoozed row returns to Upcoming at exactly the 7-day mark, not just after it")
    func snoozedRowReturnsAtExactSevenDayBoundary() async throws {
        let window = Self.eightAMWindow(digestHorizonDays: 5)
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let clock = MutableClock(Self.now)
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: window, clock: clock.now
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()

        try await harness.scheduler.snooze(contactId: contact.id) // scheduledFor == now + 7d
        await viewModel.load()
        #expect(viewModel.totalCount == 0) // now + 7d is outside the 5-day horizon

        clock.advance(by: 7 * 86_400) // now' == now + 7d, exactly the snooze slot
        await viewModel.load()

        #expect(viewModel.totalCount == 1)
        #expect(viewModel.groups.flatMap(\.rows).first?.scheduledFor == clock.now())
    }

    /// §14 PR22's "later caught-up beats a stale snooze": the pass folds the
    /// floor into `max(now, overdueAt, floor)`, so a fresh `lastInteractedAt`
    /// whose due date is later than the snooze wins.
    @Test("A caught-up after a snooze computes the row from the fresh lastInteractedAt, not the stale snooze")
    func caughtUpAfterSnoozeBeatsStaleSnooze() async throws {
        let window = Self.eightAMWindow()
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository([contact])
        let harness = await UpcomingHarness(contacts: contacts, window: window, clock: { Self.now })
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()

        try await harness.scheduler.snooze(contactId: contact.id) // pending cadence @ now + 7d
        await viewModel.load()
        #expect(viewModel.groups.flatMap(\.rows).first?.scheduledFor == Self.now.addingTimeInterval(7 * 86_400))

        // A caught-up (from Contact Detail, say) moves lastInteractedAt to
        // `now`. Widening the cadence to 10 days makes the fresh due date
        // (now + 10d) later than the stale snooze (now + 7d) — unambiguously
        // distinct — while staying inside the default 14-day horizon. The
        // contact edit's pass run rewrites the row.
        var caughtUp = contact
        caughtUp.cadenceDays = 10
        caughtUp.lastInteractedAt = Self.now
        try await contacts.upsert(caughtUp)
        try await harness.scheduler.run(for: contact.id)
        await viewModel.load()

        // `waitUntil` rather than a bare `#expect`: the writes above also
        // reach this view model's own `observeSchedule()` subscription, so
        // an emission can still be in flight.
        let expected = Self.now.addingTimeInterval(10 * 86_400)
        let sawFreshDate = await waitUntil {
            viewModel.groups.flatMap(\.rows).first?.scheduledFor == expected
        }
        #expect(sawFreshDate)
    }

    /// The real action: with cadence *unchanged* at 3 days, the fresh due
    /// date (now + 3d) is *earlier* than the stale snooze (now + 7d), so the
    /// row shows the fresh date only if `markCaughtUp` clears the pending
    /// snooze row before the pass rewrites it (PR #49 hosted review).
    @Test("Caught up after a snooze with a short cadence shows the fresh date, not the stale snooze")
    func caughtUpAfterSnoozeShowsFreshDateWithShortCadence() async throws {
        let window = Self.eightAMWindow()
        let contact = Self.contact(cadenceDays: 3, lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: window, clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()

        try await harness.scheduler.snooze(contactId: contact.id) // pending cadence @ now + 7d
        await viewModel.load()
        #expect(viewModel.groups.flatMap(\.rows).first?.scheduledFor == Self.now.addingTimeInterval(7 * 86_400))

        await viewModel.markCaughtUp(contactId: contact.id)

        let expected = Self.now.addingTimeInterval(3 * 86_400)
        let sawFreshDate = await waitUntil {
            viewModel.groups.flatMap(\.rows).first?.scheduledFor == expected
        }
        #expect(sawFreshDate)
        #expect(viewModel.groups.flatMap(\.rows).first?.scheduledFor != Self.now.addingTimeInterval(7 * 86_400))
    }

    /// The pass resolves a snooze floor with `includingContainingSlot: false`
    /// (a floor is always a future slot start). Under a midnight-anchored
    /// window the floor (day+7 at 08:00) sits inside day+7's slot, so the
    /// correct answer is day+8's midnight; a containing-slot search would
    /// snap backward to day+7's midnight, 8 hours before the floor.
    @Test("A snoozed row forward-snaps past its own day under a midnight-anchored window, not backward into it")
    func snoozedRowForwardSnapsAcrossMidnightAnchoredWindow() async throws {
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 20)
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]), window: window, clock: { Self.now }
        )
        try await harness.scheduler.runFull()
        let viewModel = harness.viewModel
        await viewModel.load()

        try await harness.scheduler.snooze(contactId: contact.id) // floor == now + 7d, at now's 08:00
        await viewModel.load()

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = UpcomingFixtures.utc
        let snoozeTarget = Self.now.addingTimeInterval(7 * 86_400)
        let snoozeDayMidnight = utcCalendar.startOfDay(for: snoozeTarget)
        let nextDayMidnight = utcCalendar.date(byAdding: .day, value: 1, to: snoozeDayMidnight)

        let row = try #require(viewModel.groups.flatMap(\.rows).first)
        #expect(row.scheduledFor == nextDayMidnight)
        #expect(row.scheduledFor != snoozeDayMidnight)
    }

    @Test("Two concurrent load() calls subscribe to observeSchedule() exactly once")
    func concurrentLoadSubscribesOnce() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc),
            clock: { Self.now }
        )
        let viewModel = harness.viewModel

        async let firstLoad: () = viewModel.load()
        async let secondLoad: () = viewModel.load()
        _ = await (firstLoad, secondLoad)

        #expect(await harness.reminders.scheduleSubscriptionCount() == 1)
    }
}
