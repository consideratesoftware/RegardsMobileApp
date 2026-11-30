import Foundation
@testable import Regards

/// A manually-releasable async gate for tests that need to pause a
/// suspension point deterministically — e.g. holding a `load()` call's
/// `fetchTracked()` await open so a test can fire a row action while that
/// load is still in flight, instead of hoping a real race reproduces on a
/// given run.
actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var waiterCount = 0

    /// Suspends until `open()` is called, unless the gate is already open.
    func wait() async {
        waiterCount += 1
        let arrived = arrivalWaiters
        arrivalWaiters = []
        for continuation in arrived { continuation.resume() }
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// Suspends until at least one call to `wait()` has been made — lets a
    /// test know a background `Task` has genuinely reached the gated
    /// suspension point before proceeding, instead of guessing with a
    /// `Task.yield()`.
    func waitUntilArrived() async {
        if waiterCount > 0 { return }
        await withCheckedContinuation { continuation in
            arrivalWaiters.append(continuation)
        }
    }

    /// How many calls to `wait()` have been made. Lets a test poll, with a
    /// bound, for an arrival that only reverted code would make.
    var arrivalCount: Int { waiterCount }

    /// Whether `open()` has been called and the gate has not been closed
    /// since. Lets a test poll, with a bound, for a task that finishes.
    var isOpened: Bool { isOpen }

    /// Releases every call currently suspended in `wait()`, and every future
    /// one, immediately.
    func open() {
        isOpen = true
        let toResume = waiters
        waiters = []
        for continuation in toResume { continuation.resume() }
    }

    /// Resets the gate to closed and clears the arrival count, for a test
    /// that needs a second, independently-gated `wait()` round after the
    /// first has already been opened.
    func close() {
        isOpen = false
        waiterCount = 0
    }
}

/// Wraps a `ContactRepository`, delaying `fetchTracked()` specifically until
/// `gate` is opened — the one read `OverdueViewModel`/`UpcomingViewModel`'s
/// `performLoad()` awaits before checking `loadGeneration`. Every other
/// method passes straight through, so a row action's own writes (`fetch`,
/// `upsert`/`updateLastInteractedAt`) are never gated.
struct GatedFetchTrackedContactRepository: ContactRepository {
    let wrapped: any ContactRepository
    let gate: AsyncGate

    func fetchAll() async throws -> [Contact] { try await wrapped.fetchAll() }
    func fetchTracked() async throws -> [Contact] {
        await gate.wait()
        return try await wrapped.fetchTracked()
    }
    func fetch(id: UUID) async throws -> Contact? { try await wrapped.fetch(id: id) }
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        try await wrapped.fetchMembers(ofGroup: groupId)
    }
    func upsert(_ contact: Contact) async throws { try await wrapped.upsert(contact) }
    func archive(id: UUID, at: Date) async throws { try await wrapped.archive(id: id, at: at) }
    func observeTracked() async -> AsyncStream<[Contact]> { await wrapped.observeTracked() }
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws {
        try await wrapped.updateReconciledFields(id: id, fields: fields)
    }
    @discardableResult
    func updateLastInteractedAt(id: UUID, at date: Date) async throws -> Bool {
        try await wrapped.updateLastInteractedAt(id: id, at: date)
    }
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try await wrapped.updateReminderWindowOverride(id: id, window: window)
    }
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport {
        try await wrapped.fetchAllWithDiagnostics()
    }
}

/// Wraps a `ReminderRepository`, delaying `transitionState()` specifically —
/// the call `SchedulingPass.recordInteraction` makes (`updateState()` before staged
/// review round 8's compare-and-set fix). Pairs with
/// `GatedFetchTrackedContactRepository` in tests that need to hold
/// `markCaughtUp` open *before* it reaches its own trailing `performLoad()`
/// call: without also gating this, `markCaughtUp`'s scheduler and logging
/// writes would race ahead unblocked, reach its own `performLoad()`, and
/// self-correct before the test can observe the "flash" window the
/// `loadGeneration` bump exists to close.
struct GatedTransitionStateReminderRepository: ReminderRepository {
    let wrapped: any ReminderRepository
    let gate: AsyncGate
    /// Throw once released, for a test that needs the held write to fail.
    var fails = false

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
        await gate.wait()
        if fails { throw RepositoryFakeFailure() }
        return try await wrapped.transitionState(id: id, from: from, to: to)
    }
    func delete(id: UUID) async throws { try await wrapped.delete(id: id) }
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> { await wrapped.observeSchedule() }
    func fetchSchedule() async throws -> ScheduleSnapshot { try await wrapped.fetchSchedule() }
}

/// Holds `fetchSchedule()` open: the one read `OverdueViewModel.performLoad()`
/// awaits before checking `loadGeneration`. Every other method passes
/// straight through, so a row action's own writes are never gated.
struct GatedFetchScheduleReminderRepository: ReminderRepository {
    let wrapped: any ReminderRepository
    let gate: AsyncGate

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
        await gate.wait()
        return try await wrapped.fetchSchedule()
    }
}

/// Counts calls so a fake can treat the first one differently.
actor CallCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
    func value() -> Int { count }
}

/// Gates only the **first** `fetch(id:)`; every later call passes straight
/// through.
///
/// A plain `AsyncGate` is binary — opening it releases every waiter — so it
/// cannot express "hold the stale load parked while a newer load runs to
/// completion", which is the only arrangement that actually exercises a
/// generation guard. This can: load #1 parks forever until released, load #2
/// completes normally, then load #1 resumes holding a stale generation.
struct GatedFirstFetchContactRepository: ContactRepository {
    let wrapped: any ContactRepository
    let gate: AsyncGate
    let counter: CallCounter
    /// Make the gated first fetch *throw* after it is released. Without
    /// this a stale load re-reads the same contact and writes an identical
    /// value, so the test cannot tell a guarded load from an unguarded one —
    /// it passes either way. Failing that read drives the `catch` path the
    /// guard actually has to protect, which nils `contact` outright.
    var firstFetchFails = false

    func fetchAll() async throws -> [Contact] { try await wrapped.fetchAll() }
    func fetchTracked() async throws -> [Contact] { try await wrapped.fetchTracked() }
    func fetch(id: UUID) async throws -> Contact? {
        if await counter.next() == 1 {
            await gate.wait()
            if firstFetchFails { throw RepositoryFakeFailure() }
        }
        return try await wrapped.fetch(id: id)
    }
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        try await wrapped.fetchMembers(ofGroup: groupId)
    }
    func upsert(_ contact: Contact) async throws { try await wrapped.upsert(contact) }
    func archive(id: UUID, at: Date) async throws { try await wrapped.archive(id: id, at: at) }
    func observeTracked() async -> AsyncStream<[Contact]> { await wrapped.observeTracked() }
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws {
        try await wrapped.updateReconciledFields(id: id, fields: fields)
    }
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try await wrapped.updateReminderWindowOverride(id: id, window: window)
    }
}

/// Holds `upsert(_:)` open — the write `SchedulingPass.snooze` makes.
/// `GatedTransitionStateReminderRepository` gates the *transition* that
/// `recordInteraction(.caughtUp)` makes; this gates the *insert* that
/// `snooze` makes, which is what R61(a) needed and did not have: without it
/// there was no way to hold a snooze open at its write and land a competing
/// reload inside that window.
struct GatedUpsertReminderRepository: ReminderRepository {
    let wrapped: any ReminderRepository
    let gate: AsyncGate
    /// Throw once released, for a test that needs the held write to fail.
    var fails = false

    func fetchAllPending() async throws -> [ScheduledReminder] { try await wrapped.fetchAllPending() }
    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        try await wrapped.fetchPending(forContact: contactId)
    }
    func upsert(_ reminder: ScheduledReminder) async throws {
        await gate.wait()
        if fails { throw RepositoryFakeFailure() }
        try await wrapped.upsert(reminder)
    }
    func updateState(id: UUID, state: ReminderState) async throws {
        try await wrapped.updateState(id: id, state: state)
    }
    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        try await wrapped.transitionState(id: id, from: from, to: to)
    }
    func delete(id: UUID) async throws { try await wrapped.delete(id: id) }
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> { await wrapped.observeSchedule() }
    func fetchSchedule() async throws -> ScheduleSnapshot { try await wrapped.fetchSchedule() }
}

/// Holds `fetch(id:)` open. `GatedFetchTrackedContactRepository` above gates
/// the *list* read a screen load makes; this gates the *single-contact* read
/// `SchedulingPass.snooze` makes for its R54 precondition, which is the
/// suspension R59's caught-up race interleaves at. Lets a test put a
/// `recordInteraction(.caughtUp)` inside that exact window instead of hoping
/// a real race reproduces.
struct GatedFetchByIDContactRepository: ContactRepository {
    let wrapped: any ContactRepository
    let gate: AsyncGate

    func fetchAll() async throws -> [Contact] { try await wrapped.fetchAll() }
    func fetchTracked() async throws -> [Contact] { try await wrapped.fetchTracked() }
    func fetch(id: UUID) async throws -> Contact? {
        await gate.wait()
        return try await wrapped.fetch(id: id)
    }
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        try await wrapped.fetchMembers(ofGroup: groupId)
    }
    func upsert(_ contact: Contact) async throws { try await wrapped.upsert(contact) }
    func archive(id: UUID, at: Date) async throws { try await wrapped.archive(id: id, at: at) }
    func observeTracked() async -> AsyncStream<[Contact]> { await wrapped.observeTracked() }
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws {
        try await wrapped.updateReconciledFields(id: id, fields: fields)
    }
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try await wrapped.updateReminderWindowOverride(id: id, window: window)
    }
}

/// Wraps an `InteractionRepository` so the **first** `append` parks on `gate`
/// and then throws, which is a log write that is still in flight when a
/// competing mutation arrives and then fails. Every later `append` passes
/// straight through, except that, when `secondGate` is set, the second one
/// parks on it first and then succeeds. R60 needs both: the first append is
/// the failing action whose compensation must not revert anything newer, the
/// second is the newer catch-up that must survive it.
struct GatedFailingAppendInteractionRepository: InteractionRepository {
    let wrapped: any InteractionRepository
    let gate: AsyncGate
    var secondGate: AsyncGate?
    let counter = CallCounter()

    func fetchRecent(forContact contactId: UUID, limit: Int) async throws -> [InteractionLog] {
        try await wrapped.fetchRecent(forContact: contactId, limit: limit)
    }

    func append(_ log: InteractionLog) async throws {
        switch await counter.next() {
        case 1:
            await gate.wait()
            throw RepositoryFakeFailure()
        case 2:
            if let secondGate { await secondGate.wait() }
            try await wrapped.append(log)
        default:
            try await wrapped.append(log)
        }
    }
}
