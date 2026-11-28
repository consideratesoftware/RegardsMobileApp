import Foundation
@testable import Regards

/// The shared in-memory `ReminderRepository` fake (see `RepositoryFakes.swift`
/// for the rest). With a `schedule` source it also serves the
/// `ScheduleSnapshot` the Overdue and Upcoming screens read.
actor StubReminderRepository: ReminderRepository {
    private var reminders: [ScheduledReminder]
    private let failure: RepositoryFakeFailure?
    /// Independent of `failure`: lets a test make reads succeed and only
    /// `upsert` fail — e.g. `OverdueViewModel.snooze`'s failure path re-reads
    /// through the same `reminders` reference `SchedulingPass.snooze` writes
    /// through, so making the whole repository fail would fail the *restore*
    /// read too, not just the write under test.
    private let upsertFailure: RepositoryFakeFailure?
    /// Independent of both above, and mutable rather than init-time (unlike
    /// `upsertFailure`): a test needs a *real* `scheduler.snooze()` /
    /// `recordInteraction(.caughtUp)` transition to succeed first, to set up
    /// the genuinely pending row a later restore attempts to touch, and only
    /// THEN wants the *restore's* own transition to fail —
    /// `armTransitionFailure` lets a test flip this on partway through, after
    /// that setup, rather than needing it armed from construction. Proves the
    /// double-failure case none of the three ViewModels' restore call sites had
    /// before (staged review round 8): `recordInteraction(.caughtUp)` clears a
    /// real snooze, the log write then fails, and the compensating restore
    /// *also* fails — the method must still return cleanly, not throw past its
    /// own catch block.
    private var transitionFailureFrom: ReminderState?
    /// The contacts a `ScheduleSnapshot` is built from. `nil` keeps the old
    /// behavior: no snapshot (the stream finishes, a fetch throws).
    private let schedule: StubContactRepository?
    private let window: ReminderWindow
    /// The tracked contacts from the latest `observeTracked()` emission (or
    /// the read at subscribe), so a reminder write builds its snapshot with no
    /// suspension and two broadcasts can't land out of order.
    private var observedContacts: [Contact] = []
    private var scheduleObservers: [UUID: AsyncStream<ScheduleSnapshot>.Continuation] = [:]
    private var lastSchedule: [UUID: ScheduleSnapshot] = [:]
    private var scheduleSubscribeCount = 0

    init(
        _ reminders: [ScheduledReminder] = [],
        failure: RepositoryFakeFailure? = nil,
        upsertFailure: RepositoryFakeFailure? = nil,
        schedule: StubContactRepository? = nil,
        window: ReminderWindow = .defaultV1(timezone: .gmt)
    ) {
        self.reminders = reminders
        self.failure = failure
        self.upsertFailure = upsertFailure
        self.schedule = schedule
        self.window = window
    }

    /// A repository whose every read throws.
    static func failing(schedule: StubContactRepository? = nil) -> StubReminderRepository {
        StubReminderRepository([], failure: RepositoryFakeFailure(), schedule: schedule)
    }

    /// Reads succeed normally; only `upsert` fails.
    static func failingUpsert(schedule: StubContactRepository? = nil) -> StubReminderRepository {
        StubReminderRepository([], upsertFailure: RepositoryFakeFailure(), schedule: schedule)
    }

    /// From this point on, any `transitionState` moving *out of* `from`
    /// fails — see the property doc comment for why this arms after
    /// construction instead of at it.
    func armTransitionFailure(from: ReminderState) {
        transitionFailureFrom = from
    }

    private func requireSuccess() throws {
        if let failure { throw failure }
    }

    /// Mirrors both production implementations, which filter on
    /// `state == .pending`. Returning every reminder regardless of state would
    /// let a fired, cancelled, or caught-up reminder keep a row in Upcoming
    /// throughout the fake-driven suite while production quietly excludes it
    /// (R23 mock/production drift).
    func fetchAllPending() async throws -> [ScheduledReminder] {
        try requireSuccess()
        return reminders.filter { $0.state == .pending }
    }

    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        try requireSuccess()
        return reminders.filter { $0.contactId == contactId && $0.state == .pending }
    }

    /// Applies the write in-memory (mirrors both production
    /// implementations), so a `SchedulingPass.snooze` write-then-read
    /// round trip is actually observable — see `StubContactRepository`'s
    /// sibling note.
    func upsert(_ reminder: ScheduledReminder) async throws {
        try requireSuccess()
        if let upsertFailure { throw upsertFailure }
        if let index = reminders.firstIndex(where: { $0.id == reminder.id }) {
            reminders[index] = reminder
        } else {
            reminders.append(reminder)
        }
        broadcastSchedule()
    }

    func updateState(id: UUID, state: ReminderState) async throws {
        try requireSuccess()
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[index].state = state
        broadcastSchedule()
    }

    /// This actor already serializes every call into it, so the check and
    /// the write below can't straddle a suspension point the way two
    /// independent GRDB write transactions could — matching
    /// `MockStore.transitionReminderState`'s equivalent note.
    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        try requireSuccess()
        if let transitionFailureFrom, transitionFailureFrom == from { throw RepositoryFakeFailure() }
        guard let index = reminders.firstIndex(where: { $0.id == id && $0.state == from }) else { return false }
        reminders[index].state = to
        broadcastSchedule()
        return true
    }

    func delete(id: UUID) async throws {
        try requireSuccess()
        reminders.removeAll { $0.id == id }
        broadcastSchedule()
    }

    /// With no `schedule` source this fake holds no contacts to build a
    /// `ScheduleSnapshot` from, so the stream finishes at once, as a failed
    /// snapshot read does. With one, it mirrors `MockStore.observeSchedule()`:
    /// the current snapshot on subscribe, then one per contact emission and
    /// per reminder write that changes it. It awaits
    /// `schedule.observeTracked()` before returning, so a write made after
    /// this returns is never missed. `failure` finishes it at once, and so
    /// does a failed contact read, as GRDB's `onError` does. An empty
    /// snapshot there would let the list show loaded over a failed load.
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> {
        scheduleSubscribeCount += 1
        guard let schedule, failure == nil else { return AsyncStream { $0.finish() } }
        let contactUpdates = await schedule.observeTracked()
        do {
            observedContacts = try await schedule.fetchTracked()
        } catch {
            return AsyncStream { $0.finish() }
        }
        let (stream, continuation) = AsyncStream.makeStream(
            of: ScheduleSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        scheduleObservers[token] = continuation
        let relay = Task { [weak self] in
            for await contacts in contactUpdates {
                await self?.contactsChanged(contacts)
            }
        }
        continuation.onTermination = { [weak self] _ in
            relay.cancel()
            Task { await self?.removeScheduleObserver(token) }
        }
        let current = snapshot(contacts: observedContacts)
        lastSchedule[token] = current
        continuation.yield(current)
        return stream
    }

    /// Tracked, active contacts by id string; their rows by the slice 1 rule
    /// (pending, fired, and cancelled non-cadence rows) by `scheduledFor`,
    /// then id; and `window`. Throws without a `schedule` source.
    func fetchSchedule() async throws -> ScheduleSnapshot {
        try requireSuccess()
        guard let schedule else { throw RepositoryFakeFailure() }
        return snapshot(contacts: try await schedule.fetchTracked())
    }

    /// Test-only instrumentation: how many times `observeSchedule()` has been
    /// called.
    func scheduleSubscriptionCount() -> Int { scheduleSubscribeCount }

    private func snapshot(contacts tracked: [Contact]) -> ScheduleSnapshot {
        let contacts = tracked
            .filter { $0.tracked && $0.archivedAt == nil }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let contactIds = Set(contacts.map(\.id))
        let rows = reminders
            .filter { row in
                let carried = row.state == .pending || row.state == .fired
                    || (row.state == .cancelled && row.kind != .cadence)
                return carried && contactIds.contains(row.contactId)
            }
            .sorted {
                if $0.scheduledFor != $1.scheduledFor { return $0.scheduledFor < $1.scheduledFor }
                return $0.id.uuidString < $1.id.uuidString
            }
        return ScheduleSnapshot(contacts: contacts, reminders: rows, window: window)
    }

    private func contactsChanged(_ contacts: [Contact]) {
        observedContacts = contacts
        broadcastSchedule()
    }

    private func removeScheduleObserver(_ token: UUID) {
        scheduleObservers.removeValue(forKey: token)
        lastSchedule.removeValue(forKey: token)
    }

    /// Yields only a snapshot that differs from the last one each observer
    /// got, as both production streams do.
    private func broadcastSchedule() {
        guard !scheduleObservers.isEmpty else { return }
        let current = snapshot(contacts: observedContacts)
        for (token, continuation) in scheduleObservers where lastSchedule[token] != current {
            lastSchedule[token] = current
            continuation.yield(current)
        }
    }
}

/// Serves reads and writes from `wrapped`, but every `observeSchedule()` call
/// returns a stream that has already finished, as GRDB's `onError` does. Counts
/// the calls so a test can tell a re-subscribe.
struct FinishedStreamReminderRepository: ReminderRepository {
    let wrapped: StubReminderRepository
    let subscriptions: CallCounter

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
    func fetchSchedule() async throws -> ScheduleSnapshot { try await wrapped.fetchSchedule() }
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> {
        _ = await subscriptions.next()
        return AsyncStream { $0.finish() }
    }
}
