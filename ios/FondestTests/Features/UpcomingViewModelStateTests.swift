import Foundation
import Testing
@testable import Fondest

/// Failure, degenerate-window, and spoken-label coverage for Upcoming.
///
/// `UpcomingViewModelBoundaryTests` owns the horizon/DST/ordering boundaries;
/// this file owns the states that leave the happy path: a repository that
/// throws, a window with no capacity, a contact that is no longer tracked, and
/// the exact string VoiceOver reads for a row.
@MainActor
struct UpcomingViewModelStateTests {

    // MARK: - Failure

    /// One snapshot read serves every row, so a failed read has no partial
    /// result to show: the screen reports the failure and offers Retry. The
    /// old code read contacts and pending rows apart and still showed the
    /// computed cadence row when only the pending read failed.
    @Test("A failing schedule read clears rows and reports failure")
    func failedScheduleReadReportsFailure() async throws {
        let contact = UpcomingFixtures.contact(systemRef: "reminder-failure", cadenceDays: 7)
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            failure: RepositoryFakeFailure(),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        #expect(harness.viewModel.loadState == .failed)
        #expect(harness.viewModel.groups.isEmpty)
        #expect(harness.viewModel.totalCount == 0)
    }

    /// Pin. A stream that finishes keeps the rows on screen, and a later
    /// `load()` subscribes again (the `Repositories.swift` stream-error note).
    @Test("A finished schedule stream keeps the rows and the next load re-subscribes")
    func finishedStreamKeepsRowsAndNextLoadResubscribes() async throws {
        let contact = UpcomingFixtures.contact(systemRef: "stream-ends", cadenceDays: 7)
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc)
        let contacts = StubContactRepository([contact])
        let stub = StubReminderRepository(
            [UpcomingFixtures.cadenceRow(for: contact, at: UpcomingFixtures.now.addingTimeInterval(2 * 86_400))],
            schedule: contacts, window: window)
        let counter = CallCounter()
        let reminders = FinishedStreamReminderRepository(wrapped: stub, subscriptions: counter)
        let viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: SchedulingPass(
                reminders: reminders, contacts: contacts, interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(), occasions: { _ in [] },
                clock: { UpcomingFixtures.now }),
            window: window,
            clock: { UpcomingFixtures.now }
        )

        await viewModel.load()
        // The ended stream clears the token on a spawned task; a later load
        // can subscribe again once it has.
        var resubscribed = false
        for _ in 0..<1_000 where !resubscribed {
            await viewModel.load()
            resubscribed = await counter.value() >= 2
            await Task.yield()
        }

        #expect(resubscribed)
        #expect(viewModel.loadState == .loaded)
        #expect(viewModel.totalCount == 1)
    }

    @Test("A failure after a successful load discards the stale rows")
    func failureAfterSuccessDiscardsRows() async throws {
        let contact = UpcomingFixtures.contact(systemRef: "loaded-then-failed", cadenceDays: 1)
        let loaded = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )
        try await loaded.scheduler.runFull()
        await loaded.viewModel.load()
        #expect(loaded.viewModel.loadState == .loaded)
        #expect(loaded.viewModel.totalCount > 0)

        let failing = await UpcomingHarness(
            contacts: StubContactRepository.failing(),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )
        await failing.viewModel.load()

        #expect(failing.viewModel.loadState == .failed)
        #expect(failing.viewModel.totalCount == 0)
    }

    // MARK: - Spoken label

    @Test("An occasion row speaks its label, never the raw enum case")
    func occasionRowSpeaksItsLabel() async throws {
        let contact = UpcomingFixtures.contact(systemRef: "spoken-occasion", displayName: "Leia Organa")
        let reminder = ScheduledReminder(
            contactId: contact.id,
            kind: .customOccasion,
            occasionLabel: "Jedi Order anniversary",
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "spoken-occasion"
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            reminders: [reminder],
            window: .defaultV1(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        let row = try #require(harness.rows.first)
        let label = row.accessibilityLabel
        #expect(label == "Leia Organa, Jedi Order anniversary at \(row.timeOfDayText)")
        #expect(!label.contains("customOccasion"))
        #expect(!label.contains("ReminderKind"))
    }

    @Test("A cadence row speaks name and time only, not its cadence text")
    func cadenceRowOmitsCadenceTextFromItsSpokenLabel() async throws {
        // Reversed, round 12 (Sid's call — see `UpcomingRowState
        // .accessibilityLabel`/`UpcomingRow.occasion`'s doc comments): used
        // to pin the opposite. `cadenceText` is still computed on the row
        // below (model untouched) — only the label stopped reading it.
        let contact = UpcomingFixtures.contact(
            systemRef: "spoken-cadence",
            displayName: "Han Solo",
            cadenceDays: 14
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )
        try await harness.scheduler.runFull()

        await harness.viewModel.load()

        let row = try #require(harness.rows.first)
        let cadenceText = try #require(row.cadenceText, "still computed, just unread by the label")
        #expect(row.accessibilityLabel == "Han Solo at \(row.timeOfDayText)")
        #expect(!row.accessibilityLabel.contains(cadenceText))
        #expect(!row.accessibilityLabel.contains("cadence,"))
    }

    @Test("A row with no cadence or occasion text omits the phrase entirely")
    func rowWithoutTextOmitsThePhrase() {
        let row = UpcomingRowState(
            id: .init(contactId: UUID(), kind: .cadence),
            contactId: UUID(),
            name: "Chewbacca",
            kind: .cadence,
            scheduledFor: UpcomingFixtures.now,
            channel: .phoneCall,
            cadenceText: nil,
            occasionText: nil,
            timeOfDayText: "6:00 pm",
            dayHeader: "Today"
        )

        // No double space, no dangling comma.
        #expect(row.accessibilityLabel == "Chewbacca at 6:00 pm")
    }

    // MARK: - Degenerate window

    @Test("A zero-capacity window drops cadence rows but keeps occasion rows")
    func zeroCapacityWindowKeepsOccasions() async throws {
        // R4: `nextAllowedSlot` returns nil for a window with no capacity, so
        // the pass writes no cadence row. Occasions ignore capacity, so their
        // rows must still populate Upcoming rather than leaving the screen
        // falsely empty.
        let contact = UpcomingFixtures.contact(systemRef: "zero-capacity", cadenceDays: 1)
        let monthDay = try #require(UpcomingFixtures.monthDay(daysAfterNow: 1))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: ReminderWindow(
                allowedDays: [],
                allowedTimeRanges: [],
                timezoneIdentifier: UpcomingFixtures.utc.identifier
            ),
            occasions: { contacts in
                contacts.map { ContactOccasion(contactId: $0.id, kind: .birthday, monthDay: monthDay, label: nil) }
            }
        )
        try await harness.scheduler.runFull()

        await harness.viewModel.load()

        #expect(harness.viewModel.loadState == .loaded)
        #expect(harness.rows.map(\.kind) == [.birthday])
    }

    // MARK: - Reminder state

    /// Pending and fired rows show (a row that notified today stays until
    /// its day ends, §9 contract 4); cancelled and caught-up rows never do.
    /// The old code read `fetchAllPending()` and dropped the fired row.
    @Test("Only pending and fired rows reach Upcoming", arguments: ReminderState.allCases)
    func onlyPendingAndFiredRowsReachUpcoming(state: ReminderState) async throws {
        let contact = UpcomingFixtures.contact(systemRef: "state-\(state.rawValue)")
        var reminder = ScheduledReminder(
            contactId: contact.id,
            kind: .birthday,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "state-\(state.rawValue)"
        )
        reminder.state = state
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            reminders: [reminder],
            window: .defaultV1(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        let reminderIDs = harness.rows.compactMap(\.id.reminderId)
        let shown = state == .pending || state == .fired
        #expect(reminderIDs == (shown ? [reminder.id] : []))
    }

    // MARK: - Zero cadence

    @Test("A tracked contact with a cadence of 0 days gets no cadence row")
    func zeroCadenceContactProducesNoCadenceRow() async throws {
        let zeroCadence = UpcomingFixtures.contact(systemRef: "zero-cadence", cadenceDays: 0)
        let weekly = UpcomingFixtures.contact(systemRef: "weekly", displayName: "Weekly Contact", cadenceDays: 7)
        // A stray persisted cadence row for the 0-day contact must not show.
        let stray = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: zeroCadence.id, kind: .cadence),
            contactId: zeroCadence.id,
            kind: .cadence,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "zero-cadence"
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([zeroCadence, weekly]),
            reminders: [stray],
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )
        let weeklyRow = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: weekly.id, kind: .cadence),
            contactId: weekly.id,
            kind: .cadence,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(7_200),
            osNotificationId: "weekly"
        )
        try await harness.reminders.upsert(weeklyRow)

        await harness.viewModel.load()

        #expect(harness.rows.map(\.contactId) == [weekly.id])
    }

    // MARK: - Archived contacts

    @Test("An archived but still tracked contact produces no rows")
    func archivedContactProducesNoRows() async throws {
        // The shared fake must match both production implementations, which
        // filter on `tracked && archivedAt == nil`. Filtering on `tracked`
        // alone would leave archived contacts visible in every fake-driven
        // test (R23 mock/production drift).
        var archived = UpcomingFixtures.contact(
            systemRef: "archived-but-tracked",
            displayName: "Archived Contact",
            cadenceDays: 1
        )
        archived.archivedAt = UpcomingFixtures.now.addingTimeInterval(-86_400)
        let occasion = ScheduledReminder(
            contactId: archived.id,
            kind: .birthday,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "archived-occasion"
        )
        let cadence = ScheduledReminder(
            contactId: archived.id,
            kind: .cadence,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "archived-cadence"
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([archived]),
            reminders: [occasion, cadence],
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        #expect(harness.viewModel.groups.isEmpty)
        #expect(harness.viewModel.totalCount == 0)
    }

    // MARK: - Untracked contacts

    @Test("A pending occasion for an untracked contact never reaches Upcoming")
    func untrackedContactOccasionsAreExcluded() async throws {
        let tracked = UpcomingFixtures.contact(systemRef: "tracked", displayName: "Leia Organa")
        let untracked = UpcomingFixtures.contact(
            systemRef: "untracked",
            displayName: "Archived Contact",
            tracked: false
        )
        let visible = ScheduledReminder(
            contactId: tracked.id,
            kind: .birthday,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "tracked-occasion"
        )
        let orphaned = ScheduledReminder(
            contactId: untracked.id,
            kind: .birthday,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(3_600),
            osNotificationId: "untracked-occasion"
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([tracked, untracked]),
            reminders: [visible, orphaned],
            window: .defaultV1(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        #expect(harness.rows.compactMap(\.id.reminderId) == [visible.id])
        #expect(!harness.rows.contains { $0.contactId == untracked.id })
    }
}
