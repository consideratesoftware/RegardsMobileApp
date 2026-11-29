import Foundation

/// The DEBUG-only launch-argument factory (`--regards-mock-runtime` and the
/// UI-test-only launch scenarios) plus its fixture types, which are private
/// except `DebugNotificationScheduling`, because unit tests use it too. Split
/// from `AppLaunchCoordinator.swift` to keep that file's primary type body
/// under the lint length limit — this factory only calls
/// `AppLaunchCoordinator`'s initializers, so nothing else here needed to
/// become less private except `init(mockRuntime:)` itself, which the
/// file-split forced from `private` to plain `internal`.
extension AppLaunchCoordinator {
    // MARK: - Launch factory

#if DEBUG
    static func configuredForCurrentProcess() -> AppLaunchCoordinator {
        let environment = ProcessInfo.processInfo.environment
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--regards-mock-runtime") {
            return mockRuntimeLaunch(environment: environment)
        }
        if arguments.contains("--regards-launch-fails-once") {
            let runtimeFactory = FirstLaunchUITestRuntimeFactory()
            return AppLaunchCoordinator(
                dependencies: Dependencies(
                    makeRuntime: { try await runtimeFactory.makeRuntime() },
                    contactsSource: FirstLaunchUITestContactsSource(outcome: .authorized),
                    clock: { Date(timeIntervalSince1970: 1_785_600_000) }
                )
            )
        }
        if arguments.contains("--regards-first-launch-runtime") {
            let contactsOutcome = FirstLaunchUITestContactsOutcome(
                rawValue: environment["REGARDS_UI_TEST_CONTACTS_OUTCOME"] ?? "authorized"
            ) ?? .authorized
            let fixtureClock: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_785_600_000) }
            let notifications = firstLaunchNotifications(environment: environment, clock: fixtureClock)
            let contactsSource = FirstLaunchUITestContactsSource(outcome: contactsOutcome)
            let calendarSource = FirstLaunchUITestCalendarSource.forArguments(arguments)
            return AppLaunchCoordinator(
                dependencies: Dependencies(
                    makeRuntime: {
                        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
                        let store = OccasionStore(
                            contacts: contactsSource, calendar: calendarSource, clock: fixtureClock)
                        return try await AppRuntime.makeProduction(environment: environment, occasionStore: store)
                    },
                    contactsSource: contactsSource,
                    clock: fixtureClock,
                    notifications: notifications,
                    calendarSource: calendarSource
                )
            )
        }
        if arguments.contains("--regards-ready-without-runtime") {
            return AppLaunchCoordinator(
                dependencies: Dependencies(
                    makeRuntime: {
                        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
                        return try await AppRuntime.makeProduction(environment: environment)
                    },
                    contactsSource: FirstLaunchUITestContactsSource(outcome: .authorized),
                    clock: { Date(timeIntervalSince1970: 1_785_600_000) }
                ),
                testingPhase: .ready
            )
        }
        return production()
    }

    /// The first-launch fake notification center. The notification step needs
    /// a seam, so only a test that sets `REGARDS_UI_TEST_NOTIFICATION_STATUS`
    /// gets one and every other first-launch test skips the step. Never the
    /// real adapter: a system alert would cover the audits. `deny` and `fail`
    /// script the request outcome; anything else grants.
    private static func firstLaunchNotifications(
        environment: [String: String],
        clock: @escaping @Sendable () -> Date
    ) -> DebugNotificationScheduling? {
        guard let status = environment["REGARDS_UI_TEST_NOTIFICATION_STATUS"] else { return nil }
        let outcome: DebugNotificationScheduling.RequestOutcome
        switch environment["REGARDS_UI_TEST_NOTIFICATION_REQUEST_OUTCOME"] {
        case "deny": outcome = .deny
        case "fail": outcome = .fail
        default: outcome = .grant
        }
        return DebugNotificationScheduling(
            status: NotificationAuthorizationStatus(rawValue: status) ?? .notDetermined,
            requestOutcome: outcome,
            clock: clock
        )
    }

    /// The `--regards-mock-runtime` launch. It takes the environment, not
    /// `ProcessInfo`, so a unit test can build it. One notification fake goes
    /// to both the runtime's pass and the coordinator, so the requests the
    /// pass schedules are the ones Settings and tests read. The fake runs on
    /// the runtime's frozen clock: on the real clock, a request dated 60 s
    /// after the mock "now" is before the real current date, so it would read
    /// as already due and never be pending. `mockLaunchFakeUsesTheFrozenClock`
    /// pins that case.
    static func mockRuntimeLaunch(environment: [String: String]) -> AppLaunchCoordinator {
        // `unavailable` passes no notification seam at all, so a UI test
        // can check that Settings shows no Notifications section.
        let notificationStatus = environment["REGARDS_UI_TEST_NOTIFICATION_STATUS"] ?? ""
        // Never the real adapter here: a system permission alert
        // would cover the accessibility audits this launch serves.
        let notifications: DebugNotificationScheduling? = notificationStatus == "unavailable"
            ? nil
            : DebugNotificationScheduling(
                status: NotificationAuthorizationStatus(rawValue: notificationStatus) ?? .notDetermined,
                // `fail` makes the system request throw, so a UI test
                // can reach the Settings request-error line.
                requestOutcome: environment["REGARDS_UI_TEST_NOTIFICATION_REQUEST_OUTCOME"] == "fail"
                    ? .fail
                    : .grant,
                clock: { MockRepositories.defaultNow }
            )
        let runtime = AppRuntime.makeMock(
            includeDuplicateFixture: environment["REGARDS_UI_TEST_DUPLICATE_FIXTURE"] == "1",
            seedCorruptRow: environment["REGARDS_UI_TEST_SEED_CORRUPT_ROW"] == "1",
            seedZeroCapacityContact: environment["REGARDS_UI_TEST_ZERO_CAPACITY_CONTACT"] == "1",
            includeMergedFixture: environment["REGARDS_UI_TEST_MERGED_FIXTURE"] == "1",
            notifications: notifications
        )
        return AppLaunchCoordinator(mockRuntime: runtime, notifications: notifications)
    }
#else
    static func configuredForCurrentProcess() -> AppLaunchCoordinator {
        production()
    }
#endif
}

// MARK: - DEBUG fixtures

#if DEBUG
/// Fake `NotificationScheduling` for the `--regards-mock-runtime` launch and
/// unit tests. It never touches the system notification
/// center, so it never raises the permission alert. The status is whatever
/// the caller passes (the mock launch reads `REGARDS_UI_TEST_NOTIFICATION_STATUS`),
/// a request from `.notDetermined` resolves to the scripted `requestOutcome`,
/// and `send(_:)` delivers an action as if the user tapped it.
///
/// It also keeps an in-memory pending set that `schedule`, `cancel`, and
/// `pendingRequests` honor, keyed by identifier like the system's. `schedule`
/// stores each request through `UserNotificationsAdapter.makeRequest` and
/// `decode` with `clock`. A request is delivered, so no longer pending, when
/// its trigger instant (the fire date truncated to the whole second) is at or
/// before now as it is added, or when `clock` passes its fire date later, as
/// in the real center. The set has no size limit, unlike the system's 64
/// pending requests per app; see `NotificationFakeParityTests`.
/// `pendingRequests()` sorts by identifier only to keep tests deterministic.
/// The real center's order is unspecified, so a test must not rely on this one.
///
/// An actor because the status changes after a request and tests read
/// `requestCount` across tasks. `actions` and `send(_:)` are `nonisolated`:
/// `AsyncStream` and its `Continuation` are `Sendable` and thread-safe.
actor DebugNotificationScheduling: NotificationScheduling {
    enum RequestOutcome: Sendable {
        case grant
        case deny
        case fail
    }

    struct RequestFailed: Error {}

    nonisolated let actions: AsyncStream<NotificationAction>
    private nonisolated let continuation: AsyncStream<NotificationAction>.Continuation
    private var status: NotificationAuthorizationStatus
    private let requestOutcome: RequestOutcome
    /// How many times `requestAuthorization()` ran, prompt or not.
    private(set) var requestCount = 0
    private let clock: @Sendable () -> Date
    private var pending: [String: ReminderNotificationRequest] = [:]

    init(
        status: NotificationAuthorizationStatus = .notDetermined,
        requestOutcome: RequestOutcome = .grant,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        (actions, continuation) = AsyncStream.makeStream(of: NotificationAction.self, bufferingPolicy: .unbounded)
        self.status = status
        self.requestOutcome = requestOutcome
        self.clock = clock
    }

    /// Mirrors iOS: only `.notDetermined` prompts. Once decided, a request
    /// returns the existing decision without changing it.
    func requestAuthorization() async throws -> Bool {
        requestCount += 1
        guard status == .notDetermined else { return status == .authorized }
        switch requestOutcome {
        case .grant:
            status = .authorized
            return true
        case .deny:
            status = .denied
            return false
        case .fail:
            throw RequestFailed()
        }
    }

    func authorizationStatus() async -> NotificationAuthorizationStatus { status }

    func pendingRequests() async -> [ReminderNotificationRequest] {
        // A request whose time has come is delivered and no longer listed.
        let now = clock()
        pending = pending.filter { $0.value.fireDate > now }
        return pending.values.sorted { $0.identifier < $1.identifier }
    }

    func schedule(_ request: ReminderNotificationRequest) async throws {
        // Matches the real center: a request not after now is delivered at
        // once, so it replaces any pending one and is not recorded.
        pending[request.identifier] = UserNotificationsAdapter.decode(
            UserNotificationsAdapter.makeRequest(request, now: clock())
        )
    }

    func cancel(identifiers: [String]) async {
        for identifier in identifiers {
            pending[identifier] = nil
        }
    }

    /// The fake keeps no delivered list or badge, so this empties the pending set.
    func removeAll() async {
        pending = [:]
    }

    /// Simulates the user changing the permission in iOS Settings.
    func setStatus(_ newStatus: NotificationAuthorizationStatus) {
        status = newStatus
    }

    nonisolated func send(_ action: NotificationAction) {
        continuation.yield(action)
    }
}

private enum FirstLaunchUITestContactsOutcome: String {
    case authorized
    case denied
    case deniedAtLaunch = "denied-at-launch"
    case importFailsOnce = "import-fails-once"
}

private enum FirstLaunchUITestContactsError: Error {
    case fetchFailed
}

private enum FirstLaunchUITestRuntimeError: Error {
    case openFailed
}

private actor FirstLaunchUITestRuntimeFactory {
    private var shouldFail = true

    func makeRuntime() async throws -> AppRuntime {
        if shouldFail {
            shouldFail = false
            throw FirstLaunchUITestRuntimeError.openFailed
        }
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        return try await AppRuntime.makeProduction(environment: environment)
    }
}

/// The first-launch Calendar fake. `--regards-calendar-access=<not-determined|denied|restricted|full>`
/// sets the starting status. Without the argument the launch has no Calendar source, so only a test
/// that asks for one meets the onboarding Calendar step or the Settings Calendar row. A request from
/// not-determined grants full access without a system alert, which would cover the audits. It holds
/// no events.
private actor FirstLaunchUITestCalendarSource: CalendarSource {
    private var status: CalendarAuthorizationStatus

    static func forArguments(_ arguments: [String]) -> FirstLaunchUITestCalendarSource? {
        let prefix = "--regards-calendar-access="
        guard let value = arguments.first(where: { $0.hasPrefix(prefix) })?.dropFirst(prefix.count) else {
            return nil
        }
        switch value {
        case "denied": return FirstLaunchUITestCalendarSource(status: .denied)
        case "restricted": return FirstLaunchUITestCalendarSource(status: .restricted)
        case "full": return FirstLaunchUITestCalendarSource(status: .fullAccess)
        default: return FirstLaunchUITestCalendarSource(status: .notDetermined)
        }
    }

    init(status: CalendarAuthorizationStatus) {
        self.status = status
    }

    func currentAuthorization() async -> CalendarAuthorizationStatus { status }

    func requestAccess() async throws -> CalendarAuthorizationStatus {
        if status == .notDetermined { status = .fullAccess }
        return status
    }

    func fetchBirthdays(from start: Date, to end: Date) async throws -> [CalendarBirthday] { [] }
}

private actor FirstLaunchUITestContactsSource: ContactsSource {
    private let outcome: FirstLaunchUITestContactsOutcome
    private var status: ContactsAuthorizationStatus = .notDetermined
    private var remainingFetchFailures: Int

    init(outcome: FirstLaunchUITestContactsOutcome) {
        self.outcome = outcome
        if outcome == .deniedAtLaunch {
            self.status = .denied
        }
        self.remainingFetchFailures = outcome == .importFailsOnce ? 1 : 0
    }

    func currentAuthorization() async -> ContactsAuthorizationStatus { status }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        status = outcome == .denied || outcome == .deniedAtLaunch ? .denied : .authorized
        return status
    }

    func fetchAllContacts() async throws -> [SystemContact] {
        if remainingFetchFailures > 0 {
            remainingFetchFailures -= 1
            throw FirstLaunchUITestContactsError.fetchFailed
        }
        return [
            SystemContact(
                identifier: "ui-test-contact",
                givenName: "Leia",
                familyName: "Organa",
                phoneNumbers: ["+1 555 010 2000"],
                emailAddresses: ["leia@example.com"]
            ),
        ]
    }
}
#endif
