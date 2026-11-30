import Foundation
import Testing
@testable import Fondest

/// `UpcomingViewModel.markCaughtUp`'s two-write partial-failure and
/// concurrent-in-flight-load coverage, split out of
/// `UpcomingViewModelActionTests` when that suite crossed SwiftLint's
/// 300-line type body limit. Fixtures (`now`, `contact(...)`) stay shared
/// from that type rather than being duplicated here.
@MainActor
struct UpcomingViewModelRaceTests {

    nonisolated private static let now = UpcomingViewModelActionTests.now

    private static func contact(lastInteractedAt: Date) -> Contact {
        UpcomingViewModelActionTests.contact(lastInteractedAt: lastInteractedAt)
    }

    /// All day in Los Angeles with a 5-day horizon. `now` (08:00 UTC) is
    /// midnight there, so the overdue row's slot is `now` and a snooze lands
    /// at exactly now + 7d, outside the horizon.
    private static let window = ReminderWindow.allDayEveryDay(
        timezone: FixedReminderWindowRepository.defaultTimeZone, digestHorizonDays: 5
    )

    /// The partial-failure shape `markCaughtUp`'s doc comment added a reload
    /// for. One `scheduler.recordInteraction` span clears the snooze, then
    /// logs, so "only the last write fails" means `InteractionLogging`'s own
    /// second write (`contacts.updateLastInteractedAt`; the stub injects its
    /// failure through `failingUpsert`), not the transition: a transition
    /// failure ends the span before anything is logged, so it can't produce
    /// a partial-persistence case. This sets up a real pending snooze first,
    /// specifically so "the snooze is restored" is provable rather than
    /// assumed — with nothing pending the transition moves no row, which
    /// wouldn't discriminate "ran and cleared something" from "was skipped."
    ///
    /// Superseded assertion, staged review round 7: this test used to assert
    /// the pending snooze stayed cleared through the failure. It now asserts
    /// the corrected behavior — `recordInteraction` restores the exact row
    /// the transition cleared, mirroring `OverdueViewModelActionTests
    /// .markCaughtUpRestoresSnoozeAndLogsEvenWhenContactUpsertThrows`.
    @Test("A caught-up write that fails at the final upsert step restores the cleared snooze and still logs it")
    func markCaughtUpRestoresSnoozeAndLogsEvenWhenContactUpsertThrows() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository.failingUpsert([contact])
        let interactions = StubInteractionRepository()
        let harness = await UpcomingHarness(
            contacts: contacts, interactions: interactions, window: Self.window, clock: { Self.now }
        )
        let (reminders, viewModel) = (harness.reminders, harness.viewModel)
        try await harness.scheduler.runFull()
        await viewModel.load()
        #expect(viewModel.totalCount == 1)
        try await harness.scheduler.snooze(contactId: contact.id) // a real pending cadence row to restore

        await viewModel.markCaughtUp(contactId: contact.id)

        // The reminder-state write ran, then was reverted by the catch
        // block: the same pending cadence row is back, same id, same date.
        let pending = try await reminders.fetchPending(forContact: contact.id)
        #expect(pending.count == 1)
        #expect(pending[0].kind == .cadence)
        #expect(pending[0].scheduledFor == Self.now.addingTimeInterval(7 * 86_400))
        // The second write's first half (interactions.append) still truly
        // persisted — only its second half (contacts.updateLastInteractedAt,
        // failed through the stub's `failingUpsert`) threw.
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)

        // The one field that genuinely failed to write stays at its
        // pre-action value, and the restored snooze (now + 7d) falls outside
        // this 5-day horizon — `performLoad()`'s reload correctly shows
        // nothing for this contact, mirroring what the screen showed before
        // the action ran, not a freshly exposed overdue row.
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == contact.lastInteractedAt)
        #expect(viewModel.totalCount == 0)
        #expect(viewModel.groups.isEmpty)
    }

    /// The double-failure this pins (staged review round 8) — see
    /// `OverdueViewModelActionTests
    /// .markCaughtUpDoubleFailureOnRestoreStillReportsFailure`'s sibling
    /// doc comment for the full shape. `recordInteraction` clears a real
    /// snooze, `InteractionLogging` then fails, and the compensating restore
    /// (inside the same lock span) also fails — the method must
    /// still return cleanly, and the next pass must bring back the truthfully
    /// still-overdue contact's row.
    @Test("A caught-up write whose own restore also fails does not crash and still reports failure")
    func markCaughtUpDoubleFailureOnRestoreStillReportsFailure() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository.failingUpsert([contact])
        let harness = await UpcomingHarness(contacts: contacts, window: Self.window, clock: { Self.now })
        let (reminders, viewModel) = (harness.reminders, harness.viewModel)
        try await harness.scheduler.runFull()
        await viewModel.load()
        #expect(viewModel.totalCount == 1)
        try await harness.scheduler.snooze(contactId: contact.id) // a real row for `recordInteraction` to clear
        await reminders.armTransitionFailure(from: .userCaughtUp)

        let succeeded = await viewModel.markCaughtUp(contactId: contact.id)

        #expect(succeeded == false)
        #expect(try await reminders.fetchPending(forContact: contact.id).isEmpty)
        // The cadence row is stuck caught up, so Upcoming shows no row for it.
        // `lastInteractedAt` never moved, so the next pass writes the still
        // overdue contact's row again, inside the horizon.
        #expect(viewModel.totalCount == 0)
        try await harness.scheduler.runFull()
        await viewModel.load()
        #expect(viewModel.totalCount == 1)
    }

    /// The blocker this closes (staged review, predates this round —
    /// missed by three earlier reviews): `markCaughtUp`'s optimistic
    /// mutation never bumped `loadGeneration`, so a `performLoad()` already
    /// in flight when the action fired could still resolve afterward, pass
    /// its own (unbumped) generation guard, and overwrite the optimistic
    /// removal with pre-action rows — visible as a flash of the just-caught
    /// -up contact reappearing. Unlike `OverdueViewModel`, this method's
    /// success path calls `performLoad()` itself, which *also* bumps
    /// `loadGeneration` — meaning a naive test that lets everything resolve
    /// and only checks the final state would pass whether or not the fix
    /// is present, since that trailing reload eventually self-corrects
    /// either way. `GatedTransitionStateReminderRepository` closes that
    /// hole: it holds `scheduler.recordInteraction`'s write open, so this test can
    /// inspect `totalCount` in the exact window *before* `markCaughtUp`
    /// reaches its own reload — the only place the bug is actually
    /// observable.
    @Test("A load() in flight when markCaughtUp fires does not overwrite the removal before its own reload lands")
    func markCaughtUpSurvivesConcurrentInFlightLoad() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository([contact])
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5)
        let reminders = StubReminderRepository(
            [UpcomingFixtures.cadenceRow(for: contact, at: Self.now, state: .fired)],
            schedule: contacts,
            window: window
        )
        let loadGate = AsyncGate()
        let gatedSchedule = GatedFetchScheduleReminderRepository(wrapped: reminders, gate: loadGate)
        let schedulerGate = AsyncGate()
        let gatedReminders = GatedTransitionStateReminderRepository(wrapped: reminders, gate: schedulerGate)
        let viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: gatedSchedule,
            scheduler: SchedulingPass(
                reminders: gatedReminders,
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            window: window,
            clock: { Self.now }
        )
        await loadGate.open()
        await viewModel.load() // populates the initial row; gate open, so this doesn't block
        #expect(viewModel.totalCount == 1)

        // A second load, held open at fetchSchedule() — simulates a reload
        // that started just before the user tapped Caught up.
        await loadGate.close()
        let staleLoad = Task { await viewModel.load() }
        await loadGate.waitUntilArrived()

        // markCaughtUp: its optimistic mutation runs immediately, then it
        // blocks inside `scheduler.recordInteraction` before it can reach its own
        // trailing `performLoad()`.
        let action = Task { await viewModel.markCaughtUp(contactId: contact.id) }
        await schedulerGate.waitUntilArrived()
        #expect(viewModel.totalCount == 0)

        // Release the stale load now, while markCaughtUp's own reload is
        // still blocked, and wait for it to fully finish — `Task.value`
        // guarantees its write (if any) has already landed by the time this
        // returns, so the check below needs no sleep or yield-count guess.
        // If the generation bump didn't happen, this is where the contact
        // flashes back into view.
        await loadGate.open()
        await staleLoad.value
        #expect(viewModel.totalCount == 0, "the stale load must not resurrect the row before markCaughtUp's own reload")

        // Let markCaughtUp finish: its scheduler write, then its own
        // trailing reload, both now unblocked.
        await schedulerGate.open()
        _ = await action.value
        #expect(viewModel.totalCount == 0)
    }

    /// Guards stale data through the generation check, not a stale window:
    /// `performLoad()` reads `self.window` after its awaits, so once
    /// `updateWindow` has set it no load builds rows from the old window.
    /// What a parked load can still carry is the snapshot it read before
    /// `updateWindow` ran. Here that snapshot has the contact's row in 3 days
    /// (a row under the 7-day horizon too); the store has since moved it to
    /// 10 days (a row only under the 14-day horizon). The parked load is
    /// released after `updateWindow` returns, so without the
    /// `generation == loadGeneration` guard it would resurrect a row the new
    /// window drops.
    @Test("A load() in flight when updateWindow runs does not overwrite the new window's rows")
    func updateWindowSurvivesConcurrentInFlightLoad() async throws {
        let contact = UpcomingFixtures.contact(
            systemRef: "update-window-race", cadenceDays: 14,
            lastInteractedAt: Self.now.addingTimeInterval(-4 * 86_400)
        )
        let wide = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 14)
        let contacts = StubContactRepository([contact])
        let reminders = StubReminderRepository(
            [UpcomingFixtures.cadenceRow(for: contact, at: Self.now.addingTimeInterval(10 * 86_400))],
            schedule: contacts,
            window: wide
        )
        let staleSnapshot = ScheduleSnapshot(
            contacts: [contact],
            reminders: [UpcomingFixtures.cadenceRow(for: contact, at: Self.now.addingTimeInterval(3 * 86_400))],
            window: wide
        )
        let gate = AsyncGate()
        let parked = ParkFirstFetchScheduleReminderRepository(
            wrapped: reminders, gate: gate, counter: CallCounter(), staleSnapshot: staleSnapshot
        )
        let viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: parked,
            scheduler: makeScheduler(reminders: reminders, contacts: contacts, clock: { Self.now }),
            window: wide,
            clock: { Self.now }
        )
        let staleLoad = Task { await viewModel.load() }
        await gate.waitUntilArrived()

        await viewModel.updateWindow(
            ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 7)
        )
        #expect(viewModel.totalCount == 0)

        await gate.open()
        await staleLoad.value

        #expect(viewModel.totalCount == 0, "the stale load must not resurrect a row from its old snapshot")
        #expect(viewModel.horizonDays == 7)
    }
}

/// Upcoming's Caught up against a snapshot from some other write (a pass
/// run, a notification action) that lands while the Caught up write is
/// still held behind SchedulingPass's lock.
@MainActor
struct UpcomingViewModelCaughtUpEmissionTests {

    nonisolated private static let now = UpcomingViewModelActionTests.now

    /// The old code removed the row but did not hide it, so the foreign
    /// snapshot, which still has the cadence row, put it back.
    @Test("Caught up keeps the row hidden through a foreign emission and restores it when the write fails")
    func markCaughtUpKeepsRowHiddenUntilWriteFails() async throws {
        let contact = UpcomingViewModelActionTests.contact(lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let bystander = UpcomingViewModelActionTests.contact(lastInteractedAt: Self.now)
        let contacts = StubContactRepository([contact, bystander])
        let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5)
        let reminders = StubReminderRepository(
            [UpcomingFixtures.cadenceRow(for: contact, at: Self.now, state: .fired)],
            schedule: contacts,
            window: window
        )
        let gate = AsyncGate()
        let gated = GatedTransitionStateReminderRepository(wrapped: reminders, gate: gate, fails: true)
        let viewModel = UpcomingViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: SchedulingPass(
                reminders: gated,
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            window: window,
            clock: { Self.now }
        )
        await viewModel.load()
        #expect(viewModel.totalCount == 1)

        let action = Task { await viewModel.markCaughtUp(contactId: contact.id) }
        await gate.waitUntilArrived()
        // A write from elsewhere, straight to the store, so it emits. The
        // row is past the horizon, so it adds no row of its own.
        try await reminders.upsert(
            UpcomingFixtures.cadenceRow(for: bystander, at: Self.now.addingTimeInterval(10 * 86_400)))
        var reappeared = false
        for _ in 0..<200 where !reappeared {
            await Task.yield()
            reappeared = viewModel.totalCount > 0
        }
        #expect(!reappeared, "a foreign snapshot must not put the row back while Caught up runs")

        await gate.open()
        #expect(await action.value == false)
        #expect(viewModel.totalCount == 1, "a failed Caught up brings the row back")
    }
}

/// Parks only the **first** `fetchSchedule()` until `gate` opens, then
/// returns `staleSnapshot` (what that read saw before later writes); every
/// later call passes straight through. `GatedFetchScheduleReminderRepository`
/// is binary, so a second load would park behind the first and the test could
/// not let `updateWindow` finish while the stale load is still held.
private struct ParkFirstFetchScheduleReminderRepository: ReminderRepository {
    let wrapped: any ReminderRepository
    let gate: AsyncGate
    let counter: CallCounter
    let staleSnapshot: ScheduleSnapshot

    func fetchAllPending() async throws -> [ScheduledReminder] { try await wrapped.fetchAllPending() }
    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        try await wrapped.fetchPending(forContact: contactId)
    }
    func upsert(_ reminder: ScheduledReminder) async throws { try await wrapped.upsert(reminder) }
    func updateState(id: UUID, state: ReminderState) async throws {
        try await wrapped.updateState(id: id, state: state)
    }
    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        try await wrapped.transitionState(id: id, from: from, to: to)
    }
    func delete(id: UUID) async throws { try await wrapped.delete(id: id) }
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> { await wrapped.observeSchedule() }
    func fetchSchedule() async throws -> ScheduleSnapshot {
        if await counter.next() == 1 {
            await gate.wait()
            return staleSnapshot
        }
        return try await wrapped.fetchSchedule()
    }
}
