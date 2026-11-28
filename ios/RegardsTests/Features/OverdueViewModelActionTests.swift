import Foundation
import Testing
@testable import Regards

/// "Caught up" persistence and cross-screen live updates for
/// `OverdueViewModel` (ARCHITECTURE.md §14 PR22). `OverdueViewModelTests`
/// owns the pure `makeOverdueRow` day-math suite; this file owns the async
/// action and `observeSchedule()` behavior.
@MainActor
struct OverdueViewModelActionTests {

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func overdueContact(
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

    /// A fresh `OverdueViewModel` and `SchedulingPass` over one
    /// `StubReminderRepository` that serves the snapshot from `contacts`
    /// (tests that need to observe a snooze's write-through construct their
    /// own `reminders` with `schedule: contacts` and pass it in).
    static func viewModel(
        contacts: StubContactRepository,
        interactions: any InteractionRepository = StubInteractionRepository(),
        reminders: StubReminderRepository? = nil,
        clock: @escaping @Sendable () -> Date = { Self.now }
    ) -> OverdueViewModel {
        let reminders = reminders ?? StubReminderRepository(schedule: contacts)
        return OverdueViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: SchedulingPass(
                reminders: reminders,
                contacts: contacts,
                interactions: interactions,
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: clock
            ),
            clock: clock
        )
    }

    /// One snapshot read serves every row, so a failed read has no partial
    /// result to show: the screen reports the failure and offers Retry. The
    /// old code read contacts and pending rows apart and showed the rows when
    /// only the pending read failed.
    @Test("A failing schedule read reports failure and shows no rows")
    func failedScheduleReadReportsFailure() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let reminders = StubReminderRepository.failing(schedule: contacts)
        let viewModel = Self.viewModel(contacts: contacts, reminders: reminders)

        await viewModel.load()

        #expect(viewModel.rows.isEmpty)
        #expect(viewModel.loadState == .failed)
    }

    @Test("Caught up removes the row instantly and persists the interaction")
    func markCaughtUpRemovesRowAndPersists() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = Self.viewModel(contacts: contacts, interactions: interactions)
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        await viewModel.markCaughtUp(contactId: contact.id)

        #expect(viewModel.rows.isEmpty)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == Self.now)
    }

    @Test("A failing caught-up write reloads to restore the true state")
    func markCaughtUpFailureReloads() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository.failing()
        let viewModel = Self.viewModel(contacts: contacts, interactions: interactions)
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        await viewModel.markCaughtUp(contactId: contact.id)

        // The write failed, so a fresh load restores the still-overdue row
        // rather than leaving the optimistic removal standing.
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
    }

    /// The three-write partial-failure shape `markCaughtUpFailureReloads`
    /// above doesn't reach: that test fails `interactions.append` itself, so
    /// nothing persists at all. Correctness fix (staged review #7) reordered
    /// `markCaughtUp` to clear the snooze *before* `InteractionLogging`,
    /// and TF-07d moved both into `scheduler.recordInteraction`'s one lock
    /// span — so "only the last write fails" means `InteractionLogging`'s own
    /// second write (`contacts.updateLastInteractedAt`; the stub injects its
    /// failure through `failingUpsert`), not the transition: a transition
    /// failure blocks everything after it by construction, so it can't
    /// produce a partial-persistence case. This sets up a real pending snooze
    /// first, specifically so "the snooze is restored" is provable rather
    /// than assumed — with nothing pending the transition moves no row,
    /// which wouldn't discriminate "ran and cleared something" from "was
    /// skipped."
    ///
    /// Superseded assertion, staged review round 7: this test used to assert
    /// the pending snooze stayed cleared through the failure — the bug the
    /// coordinator's own round-4 instruction introduced (the transition ran
    /// before `InteractionLogging`, uncompensated). It now asserts the
    /// corrected behavior: `recordInteraction` restores the exact row the
    /// transition cleared before it rethrows.
    @Test("A caught-up write that fails at the final upsert step restores the cleared snooze and still logs it")
    func markCaughtUpRestoresSnoozeAndLogsEvenWhenContactUpsertThrows() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository.failingUpsert([contact])
        let interactions = StubInteractionRepository()
        let reminders = StubReminderRepository(schedule: contacts)
        let scheduler = SchedulingPass(
            reminders: reminders,
            contacts: contacts,
            interactions: interactions,
            window: FixedReminderWindowRepository(),
            occasions: { _ in [] },
            clock: { Self.now }
        )
        let viewModel = OverdueViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: scheduler,
            clock: { Self.now }
        )
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
        try await scheduler.snooze(contactId: contact.id) // a real pending cadence row to restore

        await viewModel.markCaughtUp(contactId: contact.id)

        // The reminder-state write ran, then was reverted by the catch
        // block: the same pending cadence row is back, same id, same date —
        // not a freshly computed `now + 7d`.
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
        // pre-action value, and the restored snooze suppresses the row from
        // Overdue exactly as it did before the action ran — a failed action
        // must not leave the contact newly exposed as overdue when it was
        // snoozed a moment ago.
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == contact.lastInteractedAt)
        #expect(viewModel.rows.isEmpty)
    }

    /// The double-failure this pins (staged review round 8, "untested in
    /// all three ViewModels' restore helpers"): `recordInteraction` clears a
    /// real snooze, `InteractionLogging` then fails, and the compensating
    /// restore inside the same lock span *also* fails. The method must
    /// still return cleanly — not crash, not throw past its own catch
    /// block — and the reload after it must show the screen's true,
    /// currently-persisted state rather than a state this failed restore
    /// only wished were true.
    @Test("A caught-up write whose own restore also fails does not crash and still reports failure")
    func markCaughtUpDoubleFailureOnRestoreStillReportsFailure() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository.failingUpsert([contact])
        let interactions = StubInteractionRepository()
        let reminders = StubReminderRepository(schedule: contacts)
        let scheduler = SchedulingPass(
            reminders: reminders,
            contacts: contacts,
            interactions: interactions,
            window: FixedReminderWindowRepository(),
            occasions: { _ in [] },
            clock: { Self.now }
        )
        let viewModel = OverdueViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: scheduler,
            clock: { Self.now }
        )
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
        try await scheduler.snooze(contactId: contact.id) // a real row for `recordInteraction` to clear
        // Armed after the snooze above, not at construction: the
        // `.pending → .userCaughtUp` transition must still succeed so there
        // is something genuine for the restore to fail at reverting.
        await reminders.armTransitionFailure(from: .userCaughtUp)

        let succeeded = await viewModel.markCaughtUp(contactId: contact.id)

        #expect(succeeded == false)
        // The row is genuinely stuck at `.userCaughtUp` — the restore never
        // landed — so it correctly stays out of `fetchPending`.
        #expect(try await reminders.fetchPending(forContact: contact.id).isEmpty)
        // `lastInteractedAt` never moved (the upsert failed) and no pending
        // snooze survives to suppress the row, so the reload correctly shows
        // the contact still overdue — the screen tells the truth about what
        // actually persisted, not what the failed restore wished had.
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
    }

    /// The blocker this closes (staged review, predates this round —
    /// missed by three earlier reviews): `markCaughtUp`'s optimistic
    /// `rows.removeAll` never bumped `loadGeneration`, so a `performLoad()`
    /// already in flight when the action fired would still pass its own
    /// `guard generation == loadGeneration` after finishing and overwrite
    /// the optimistic removal with its own pre-action row set — the contact
    /// reappears. `GatedFetchScheduleReminderRepository` makes this
    /// deterministic instead of hoping a real race reproduces: it holds
    /// `fetchSchedule()` open until the test releases it, so the stale
    /// `load()` genuinely straddles the action instead of merely racing it.
    @Test("A load() in flight when markCaughtUp fires does not overwrite the optimistic removal")
    func markCaughtUpSurvivesConcurrentInFlightLoad() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let gate = AsyncGate()
        let interactions = StubInteractionRepository()
        let reminders = StubReminderRepository(schedule: contacts)
        let gatedSchedule = GatedFetchScheduleReminderRepository(wrapped: reminders, gate: gate)
        // Second gate, on the scheduler write — the same shape
        // `UpcomingViewModelRaceTests` already uses. Needed since round 19
        // gave `markCaughtUp` a trailing `performLoad()` on success: the
        // action can no longer be awaited inline, because its own reload
        // parks at the schedule gate below. Holding it here gives the test a
        // deterministic point where the optimistic removal has applied but
        // that reload has not yet run.
        let schedulerGate = AsyncGate()
        let gatedReminders = GatedTransitionStateReminderRepository(wrapped: reminders, gate: schedulerGate)
        let viewModel = OverdueViewModel(
            contacts: contacts,
            reminders: gatedSchedule,
            scheduler: SchedulingPass(
                reminders: gatedReminders,
                contacts: contacts,
                interactions: interactions,
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )
        await gate.open()
        await viewModel.load() // populates the initial row; gate open, so this doesn't block
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        // A second load, held open at fetchSchedule(): a reload
        // (pull-to-refresh, a retry) that started just before the user
        // tapped Caught up.
        await gate.close()
        let staleLoad = Task { await viewModel.load() }
        await gate.waitUntilArrived()

        let action = Task { await viewModel.markCaughtUp(contactId: contact.id) }
        // Parked inside `scheduler.recordInteraction`'s transition: the optimistic removal has
        // applied, its trailing reload has not run yet.
        await schedulerGate.waitUntilArrived()
        #expect(viewModel.rows.isEmpty)

        // Release the stale load while the action is still parked, so the
        // assertion below is genuinely about the generation bump and not
        // about the action's own reload having tidied up afterwards. If the
        // bump didn't happen, this is where the contact reappears.
        await gate.open()
        await staleLoad.value
        #expect(viewModel.rows.isEmpty, "the stale load must not resurrect the row before the action's own reload")

        // Now let the action finish: its write, then its trailing reload.
        await schedulerGate.open()
        _ = await action.value
        #expect(viewModel.rows.isEmpty)
    }

    /// Rerouted off a hand-rolled `contacts.upsert(...)` (staged review round
    /// 6): production's "Caught up"/"Log other" write goes through
    /// `InteractionLogging.record()`, which calls
    /// `contacts.updateLastInteractedAt`, not `upsert`. A test that simulated
    /// the other screen's write with `upsert` directly proved
    /// `observeTracked()` fires on *that* method, not the one the app
    /// actually calls — see `ContactObservationContractTests
    /// .observeTrackedEmitsOnUpdateLastInteractedAt` for the emission
    /// contract this test's write path now shares with.
    @Test("A write on the same repository through a different reference is reflected live")
    func liveUpdateReflectsWriteFromAnotherReference() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let viewModel = Self.viewModel(contacts: contacts)
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        // Simulates Contact Detail's own `ContactDetailViewModel.markCaughtUp`
        // — its `InteractionLogging` call — marking the contact caught up
        // through the same repository reference.
        let logging = InteractionLogging(contacts: contacts, interactions: StubInteractionRepository())
        try await logging.markCaughtUp(contactId: contact.id, at: Self.now)

        // The write reaches Overdue through `observeSchedule()`'s subscriber
        // Task, not a call this test itself awaits — `waitUntil` yields
        // cooperatively until it drains rather than sleeping a fixed delay.
        let sawEmpty = await waitUntil { viewModel.rows.isEmpty }
        #expect(sawEmpty)
    }

    @Test("Two concurrent load() calls subscribe to observeSchedule() exactly once")
    func concurrentLoadSubscribesOnce() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let reminders = StubReminderRepository(schedule: contacts)
        let viewModel = Self.viewModel(contacts: contacts, reminders: reminders)

        async let firstLoad: () = viewModel.load()
        async let secondLoad: () = viewModel.load()
        _ = await (firstLoad, secondLoad)

        #expect(await reminders.scheduleSubscriptionCount() == 1)
        // The subscription still works after the race: a write from another
        // reference is still picked up.
        var updated = contact
        updated.lastInteractedAt = Self.now
        try await contacts.upsert(updated)
        let sawEmpty = await waitUntil { viewModel.rows.isEmpty }
        #expect(sawEmpty)
    }

    /// Round 19's blocker, which the generation bump provably cannot cover.
    /// `markCaughtUpSurvivesConcurrentInFlightLoad` above pins a load
    /// already in flight *when the action fires* — the bump invalidates
    /// that one. This pins a load that starts **after** the bump: it
    /// carries a newer generation, so it applies legitimately, and if its
    /// own fetch resolved before the action's write committed it re-adds the
    /// row from pre-action state. Nothing corrected that, so the contact sat
    /// in Overdue for the rest of the session.
    ///
    /// The fix is the trailing `performLoad()` on the success path, which
    /// `UpcomingViewModel.markCaughtUp` always had and this one did not —
    /// the bug was that asymmetry, not a missing mechanism.
    @Test("A load() starting after the generation bump cannot strand the row in Overdue")
    func markCaughtUpReloadCorrectsLoadStartedAfterGenerationBump() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let gate = AsyncGate()
        let reminders = StubReminderRepository(schedule: contacts)
        let gatedSchedule = GatedFetchScheduleReminderRepository(wrapped: reminders, gate: gate)
        let schedulerGate = AsyncGate()
        let gatedReminders = GatedTransitionStateReminderRepository(wrapped: reminders, gate: schedulerGate)
        let viewModel = OverdueViewModel(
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
            clock: { Self.now }
        )
        await gate.open()
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        // The action bumps the generation, removes the row optimistically,
        // then parks before its write commits.
        let action = Task { await viewModel.markCaughtUp(contactId: contact.id) }
        await schedulerGate.waitUntilArrived()
        #expect(viewModel.rows.isEmpty)

        // A reload starting *now* — after the bump, before the write. It
        // reads the contact as still overdue and puts the row back.
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id],
                "precondition: a post-bump load legitimately re-adds the row")

        // The action's write then commits and its trailing reload runs,
        // which is the only thing that can correct the row set now.
        await schedulerGate.open()
        _ = await action.value
        #expect(viewModel.rows.isEmpty, "the trailing reload must clear the row the post-bump load restored")
    }

    /// A fired row keeps its old `snoozedUntil`. Only a pending cadence row is a
    /// snooze, so the contact stays in Overdue.
    @Test("A fired cadence row with a leftover snooze floor does not hide the contact")
    func firedRowWithLeftoverSnoozeDoesNotHideTheContact() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let fired = ScheduledReminder(
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: Self.now.addingTimeInterval(-3_600),
            osNotificationId: "contact-\(contact.id.uuidString)-cadence",
            state: .fired,
            snoozedUntil: Self.now.addingTimeInterval(7 * 86_400)
        )
        let contacts = StubContactRepository([contact])
        let viewModel = Self.viewModel(
            contacts: contacts,
            reminders: StubReminderRepository([fired], schedule: contacts))

        await viewModel.load()

        #expect(viewModel.rows.map(\.contactId) == [contact.id])
    }

    /// Pin. A stream that finishes keeps the rows on screen, and the next
    /// `load()` subscribes again; passed with the first TF-07f commit and
    /// guards the "TF-07f decides" note in `Repositories.swift`.
    @Test("A finished schedule stream keeps the rows and the next load re-subscribes")
    func finishedStreamKeepsRowsAndNextLoadResubscribes() async throws {
        let contact = Self.overdueContact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let counter = CallCounter()
        let reminders = FinishedStreamReminderRepository(
            wrapped: StubReminderRepository(schedule: contacts), subscriptions: counter)
        let viewModel = OverdueViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: SchedulingPass(
                reminders: reminders, contacts: contacts, interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(), occasions: { _ in [] }, clock: { Self.now }),
            clock: { Self.now }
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
        #expect(viewModel.rows.map(\.contactId) == [contact.id])
        #expect(viewModel.loadState == .loaded)
    }
}
