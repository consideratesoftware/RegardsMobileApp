import Foundation
import Testing
@testable import Fondest

// MARK: - Counting repository

/// One `transitionState` call and whether it changed a row.
struct TransitionCall: Equatable {
    let id: UUID
    let from: ReminderState
    let to: ReminderState
    let applied: Bool
}

/// A `ReminderRepository` that forwards every call to a real backend and
/// counts the writes, so a test can prove a pass run changed nothing.
/// `fetchSchedule()` forwards too: the pass reads its snapshot from it.
/// `observations` counts `observeSchedule()` calls: the pass must make none.
/// `transitionLog` records every compare-and-set and whether it applied.
/// `upsertGate`, when set, holds the first `upsert` open until the gate opens:
/// the run has read its snapshot and decided, and is parked before writing.
/// `raceNextMark(to:)` models a writer outside the pass lock: on the next
/// pending-to-fired `transitionState`, the real backend's row is first set to
/// the given state with an uncounted `updateState`, so the forwarded
/// compare-and-set refuses for real. It fires once and defaults to off.
/// `setFetchFails(true)` makes `fetchSchedule()` throw, as a failed snapshot
/// read does, until it is set back to `false`.
actor CountingReminderRepository: ReminderRepository {
    private let wrapped: any ReminderRepository
    private var upsertGate: AsyncGate?
    /// Every `upsert` of a row for this contact throws, as a failed write for
    /// one contact in an otherwise healthy store.
    private let failUpsertsForContact: UUID?
    private(set) var upserts = 0
    private(set) var transitions = 0
    private(set) var transitionLog: [TransitionCall] = []
    private(set) var stateUpdates = 0
    private(set) var deletes = 0
    /// Calls to `observeSchedule()`, which the pass never makes.
    private(set) var observations = 0
    private var fetchFails = false
    private var markRace: ReminderState?

    init(_ wrapped: any ReminderRepository, upsertGate: AsyncGate? = nil, failUpsertsForContact: UUID? = nil) {
        self.wrapped = wrapped
        self.upsertGate = upsertGate
        self.failUpsertsForContact = failUpsertsForContact
    }

    /// Every write of any kind since construction.
    var writeCount: Int { upserts + transitions + stateUpdates + deletes }

    func fetchAllPending() async throws -> [ScheduledReminder] { try await wrapped.fetchAllPending() }

    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        try await wrapped.fetchPending(forContact: contactId)
    }

    func upsert(_ reminder: ScheduledReminder) async throws {
        upserts += 1
        if reminder.contactId == failUpsertsForContact { throw RepositoryFakeFailure() }
        if let gate = upsertGate {
            upsertGate = nil
            await gate.wait()
        }
        try await wrapped.upsert(reminder)
    }

    func updateState(id: UUID, state: ReminderState) async throws {
        stateUpdates += 1
        try await wrapped.updateState(id: id, state: state)
    }

    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        transitions += 1
        if let race = markRace, from == .pending, to == .fired {
            markRace = nil
            try await wrapped.updateState(id: id, state: race)
        }
        let applied = try await wrapped.transitionState(id: id, from: from, to: to)
        transitionLog.append(TransitionCall(id: id, from: from, to: to, applied: applied))
        return applied
    }

    func delete(id: UUID) async throws {
        deletes += 1
        try await wrapped.delete(id: id)
    }

    /// Holds the next `upsert` open until `gate` opens, as `upsertGate` does at init,
    /// so a test can set up rows through the pass first.
    func holdNextUpsert(on gate: AsyncGate) {
        upsertGate = gate
    }

    /// The next pending-to-fired `transitionState` finds the row already in `state`.
    func raceNextMark(to state: ReminderState) {
        markRace = state
    }

    func setFetchFails(_ fails: Bool) {
        fetchFails = fails
    }

    func fetchSchedule() async throws -> ScheduleSnapshot {
        if fetchFails { throw RepositoryFakeFailure() }
        return try await wrapped.fetchSchedule()
    }

    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> {
        observations += 1
        return await wrapped.observeSchedule()
    }
}

// MARK: - Counting contacts

/// A `ContactRepository` that forwards every call to a real backend and counts
/// `updateLastInteractedAt` calls, so a test can prove which pass calls move
/// an interaction date (§9a "Interaction span", TF-10).
actor CountingContactRepository: ContactRepository {
    private let wrapped: any ContactRepository
    private(set) var lastInteractedAtUpdates = 0

    init(_ wrapped: any ContactRepository) {
        self.wrapped = wrapped
    }

    func fetchAll() async throws -> [Contact] { try await wrapped.fetchAll() }
    func fetchTracked() async throws -> [Contact] { try await wrapped.fetchTracked() }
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
    func updateLastInteractedAt(id: UUID, at date: Date) async throws -> Bool {
        lastInteractedAtUpdates += 1
        return try await wrapped.updateLastInteractedAt(id: id, at: date)
    }
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try await wrapped.updateReminderWindowOverride(id: id, window: window)
    }
    func updateTracking(id: UUID, cadenceDays: Int?) async throws -> Bool {
        try await wrapped.updateTracking(id: id, cadenceDays: cadenceDays)
    }
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool {
        try await wrapped.updatePreferredChannel(id: id, expected: expected, channel: channel, value: value)
    }
    func choosePreferredChannel(id: UUID, channel: Channel, value: String, chosen: Bool) async throws -> Bool {
        try await wrapped.choosePreferredChannel(id: id, channel: channel, value: value, chosen: chosen)
    }
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport { try await wrapped.fetchAllWithDiagnostics() }
}

// MARK: - Pass fixture

/// One `SchedulingPass` over a real backend (GRDB or the seeded mock), a
/// movable clock, and America/New_York windows, so a test reads as dates and
/// slots. The default global window is every day 18:00-19:00 with no quiet
/// hours: a slot opens at 18:00 local each day, and occasions fire at the
/// default 09:00.
///
/// The mock backend carries its seed cast, which the pass schedules too, so
/// assertions look rows up by the test's own contact ids.
///
/// `scheduling: true` hands the pass a `ScriptedNotifications` (authorized) as
/// `notifications`, on `notificationClock` or else the pass clock. The fake's
/// clock is the instant iOS reads at each add. Otherwise the pass makes no OS calls.
/// The pass reads contacts through `contactWrites`, which counts interaction-date moves.
struct PassFixture {
    static let zone = "America/New_York"

    let repositories: RepositoryContractRepositories
    let reminders: CountingReminderRepository
    let contactWrites: CountingContactRepository
    let clock: MutableClock
    let pass: SchedulingPass
    let notifications: ScriptedNotifications?

    init(
        backend: RepositoryContractBackend,
        now: String = "2026-06-10 10:00",
        window: ReminderWindow = PassFixture.eveningWindow(),
        occasions: @escaping @Sendable ([Contact]) async -> [ContactOccasion] = { _ in [] },
        loadOccasions: @escaping @Sendable () async -> Void = {},
        unknownOccasionSources: @escaping @Sendable () async -> Set<OccasionSource> = { [] },
        upsertGate: AsyncGate? = nil,
        interactions: (any InteractionRepository)? = nil,
        scheduling: Bool = false,
        notificationClock: (@Sendable () -> Date)? = nil,
        failUpsertsForContact: UUID? = nil
    ) async throws {
        let repositories = try backend.makeRepositories()
        try await repositories.window.saveGlobal(window)
        let clock = MutableClock(Self.at(now))
        let reminders = CountingReminderRepository(
            repositories.reminders, upsertGate: upsertGate, failUpsertsForContact: failUpsertsForContact)
        let notifications = scheduling
            ? ScriptedNotifications(status: .authorized, clock: notificationClock ?? { clock.now() })
            : nil
        let contactWrites = CountingContactRepository(repositories.contacts)
        self.repositories = repositories
        self.reminders = reminders
        self.contactWrites = contactWrites
        self.clock = clock
        self.notifications = notifications
        self.pass = SchedulingPass(
            reminders: reminders,
            contacts: contactWrites,
            interactions: interactions ?? repositories.interactions,
            window: repositories.window,
            occasions: occasions,
            loadOccasions: loadOccasions,
            unknownOccasionSources: unknownOccasionSources,
            notifications: notifications,
            clock: { clock.now() }
        )
    }

    /// "yyyy-MM-dd HH:mm" in New York.
    static func at(_ local: String) -> Date {
        EngineFixtures.date(local, tz: zone)
    }

    static func eveningWindow(
        days: DayOfWeekMask = .allDays,
        start: Int = 18,
        end: Int = 19,
        quiet: TimeRange? = nil,
        zone: String = PassFixture.zone,
        occasionTime: TimeOfDay = ReminderWindow.defaultOccasionTime
    ) -> ReminderWindow {
        ReminderWindow(
            allowedDays: days,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: start), end: TimeOfDay(hour: end))],
            quietHours: quiet,
            timezoneIdentifier: zone,
            occasionTime: occasionTime
        )
    }

    /// A tracked contact with a cadence. `lastInteracted` and `createdAt`
    /// are New York local times.
    func addContact(
        _ number: Int,
        cadenceDays: Int? = 7,
        lastInteracted: String? = "2026-05-01 10:00",
        override: ReminderWindow? = nil,
        tracked: Bool = true,
        archivedAt: Date? = nil,
        createdAt: String = "2026-01-01 10:00"
    ) async throws -> Contact {
        let contact = Contact(
            id: try contractUUID(7_000 + number),
            systemContactRef: "pass-\(number)",
            displayName: "Pass \(number)",
            tracked: tracked,
            cadenceDays: cadenceDays,
            reminderWindowOverride: override,
            lastInteractedAt: lastInteracted.map(Self.at),
            createdAt: Self.at(createdAt),
            archivedAt: archivedAt
        )
        try await repositories.contacts.upsert(contact)
        return contact
    }

    /// The contact's pending cadence row, if any.
    func cadenceRow(_ contact: Contact) async throws -> ScheduledReminder? {
        try await repositories.reminders.fetchPending(forContact: contact.id).first { $0.kind == .cadence }
    }

    /// The contact's pending row of an occasion kind, if any.
    func occasionRow(_ contact: Contact, _ kind: ReminderKind) async throws -> ScheduledReminder? {
        try await repositories.reminders.fetchPending(forContact: contact.id).first { $0.kind == kind }
    }

    /// A row by id as the pass sees it (`fetchSchedule`): pending, fired, or a
    /// cancelled occasion row. `fetchPending` cannot return a fired row.
    func row(_ id: UUID) async throws -> ScheduledReminder? {
        try await repositories.reminders.fetchSchedule().reminders.first { $0.id == id }
    }

    func cadenceID(_ contact: Contact) -> UUID {
        SchedulingPass.reminderID(contactId: contact.id, kind: .cadence)
    }

    func setNow(_ local: String) {
        setNow(Self.at(local))
    }

    func setNow(_ date: Date) {
        clock.advance(by: date.timeIntervalSince(clock.now()))
    }
}

// MARK: - Mock runtime and view-model helpers

extension MockRepositories {
    /// A pass over the seed cast with the mock occasion provider, as the mock
    /// runtime composes it. The store itself seeds no occasion rows, so
    /// `runFull()` is what gives the seed cast its birthday and anniversary.
    func occasionPass(now: Date, window: ReminderWindow = MockRepositories.defaultWindow) -> SchedulingPass {
        SchedulingPass(
            reminders: reminders,
            contacts: contacts,
            interactions: interactions,
            window: self.window,
            occasions: MockRepositories.occasionProvider(now: now, window: window),
            clock: { now }
        )
    }
}

/// The pass the view-model tests hand a screen. `SchedulingPass.init` has no
/// default for `interactions` (a silent fallback is the R9 bug). This helper
/// has one only because most view-model tests never read the interaction log,
/// and 32 of their call sites would otherwise each need 4 lines for a value
/// that doesn't matter. A test that injects a failing or inspected
/// interactions repository must pass it here too, or the pass never sees it.
/// No occasions and an every-day, all-day window in America/Los_Angeles
/// (`FixedReminderWindowRepository`'s default), so Snooze lands on the first
/// local midnight at or after its floor.
func makeScheduler(
    reminders: any ReminderRepository,
    contacts: any ContactRepository,
    interactions: any InteractionRepository = StubInteractionRepository(),
    clock: @escaping @Sendable () -> Date
) -> SchedulingPass {
    SchedulingPass(
        reminders: reminders,
        contacts: contacts,
        interactions: interactions,
        window: FixedReminderWindowRepository(),
        occasions: { _ in [] },
        clock: clock
    )
}

// MARK: - Notification helpers

extension PassFixture {
    /// The OS request id of a contact's row of `kind` (§9 contract 5).
    static func requestId(_ contact: Contact, _ kind: ReminderKind = .cadence) -> String {
        "contact-\(contact.id.uuidString)-\(kind.rawValue)"
    }

    /// The fake handed to the pass. Fails the test when the fixture was built without `scheduling`.
    func scheduler() throws -> ScriptedNotifications {
        try #require(notifications, "build the fixture with scheduling: true")
    }

    /// `schedule` calls naming `identifier`, in order.
    func scheduleCalls(_ identifier: String) async throws -> [ReminderNotificationRequest] {
        try await scheduler().scheduleCalls.filter { $0.identifier == identifier }
    }

    /// The pending request with `identifier`, if any.
    func pendingRequest(_ identifier: String) async throws -> ReminderNotificationRequest? {
        try await scheduler().pendingRequests().first { $0.identifier == identifier }
    }
}
