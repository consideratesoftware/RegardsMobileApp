import Foundation
import Testing
@testable import Regards

@MainActor
struct AppLaunchCoordinatorRecoveryTests {
    static let finishSetupFailureMessage =
        "Contacts were imported, but Regards couldn't finish setup. Tap Finish setup to try again."
    nonisolated static let now = Date(timeIntervalSince1970: 1_785_600_000)

    @Test("A cancelled production open becomes visibly retryable")
    func cancelledProductionOpenCanRetry() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let runtimeFactory = CancellableRecoveryRuntimeFactory(environment: environment)
        let source = RecoveryContactsSource(status: .notDetermined)
        let launch = AppLaunchCoordinator(
            dependencies: .init(
                makeRuntime: { try await runtimeFactory.makeRuntime() },
                contactsSource: source,
                clock: { Self.now }
            )
        )

        let firstStart = Task { await launch.start() }
        await runtimeFactory.waitUntilFirstAttemptStarts()
        firstStart.cancel()
        await runtimeFactory.finishFirstAttempt()
        await firstStart.value

        #expect(launch.phase == .failed)
        #expect(launch.runtime == nil)
        #expect(launch.statusMessage != nil)

        await launch.retry()

        #expect(launch.phase == .onboarding)
        #expect(launch.runtime != nil)
        #expect(await runtimeFactory.attemptCount() == 2)
    }

    @Test("A failed browse-only save stays recoverable and retries")
    func continueWithoutContactsSaveFailureCanRetry() async throws {
        let profile = RetryingRecoveryProfileRepository(
            profile: Self.startedTrialProfile,
            failuresRemaining: 1
        )
        let source = RecoveryContactsSource(status: .denied)
        let launch = coordinator(runtime: runtime(profile: profile), source: source)

        await launch.start()
        await launch.continueWithoutContacts()

        #expect(launch.phase == .onboarding)
        #expect(launch.canContinueWithoutContacts)
        #expect(!launch.isImporting)
        #expect(launch.statusMessage != nil)
        #expect(await profile.saveCount() == 1)

        await launch.continueWithoutContacts()

        #expect(launch.phase == .ready)
        #expect(await profile.saveCount() == 2)
        #expect(try await profile.fetch().onboardingCompletedAt == Self.now)
    }

    @Test("Double-tapping import starts one permission and import pass")
    func doubleImportTapStartsOnePass() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let source = BlockingRecoveryRequestContactsSource(contacts: [Self.systemContact])
        let launch = AppLaunchCoordinator(
            dependencies: .init(
                makeRuntime: {
                    try await AppRuntime.makeProduction(environment: environment)
                },
                contactsSource: source,
                clock: { Self.now }
            )
        )
        await launch.start()

        let firstTap = Task { await launch.requestContactsAndImport() }
        await source.waitUntilRequestStarts()
        await launch.requestContactsAndImport()
        await source.finishRequest()
        await firstTap.value

        // TF-11 slice 3: the one import lands on the starter step.
        #expect(launch.phase == .onboarding)
        #expect(launch.onboardingStep == .starter)
        #expect(await source.counts() == .init(current: 2, requests: 1, fetches: 1))
        let runtime = try #require(launch.runtime)
        #expect(try await runtime.environment.contacts.fetchAll().filter {
            $0.systemContactRef == Self.systemContact.identifier
        }.count == 1)
    }

    // TF-11 slice 3 changed this flow: the import no longer saves the profile,
    // so the completion save that fails is the one `finishOnboarding()` makes
    // from the starter step.
    @Test("A successful import retries profile completion without importing twice")
    func successfulImportThenProfileSaveFailureCanBrowseAndRetry() async throws {
        let profile = RetryingRecoveryProfileRepository(
            profile: Self.startedTrialProfile,
            failuresRemaining: 1
        )
        let source = RecoveryContactsSource(
            status: .authorized,
            contacts: [Self.systemContact]
        )
        let runtime = runtime(profile: profile)
        let launch = coordinator(runtime: runtime, source: source)

        await launch.start()

        #expect(launch.phase == .onboarding)
        #expect(launch.onboardingStep == .starter)
        #expect(!launch.onboardingCompletionPending)
        #expect(launch.statusMessage == nil)
        #expect(await profile.saveCount() == 0)

        await launch.finishOnboarding()

        #expect(launch.phase == .onboarding)
        #expect(launch.onboardingCompletionPending)
        #expect(launch.canContinueWithoutContacts)
        #expect(launch.statusMessage == Self.finishSetupFailureMessage)
        #expect(try await runtime.environment.contacts.fetchAll().filter {
            $0.systemContactRef == Self.systemContact.identifier
        }.count == 1)
        #expect(try await profile.fetch().onboardingCompletedAt == nil)
        #expect(await source.counts() == .init(current: 2, requests: 0, fetches: 1))

        await launch.continueWithoutContacts()

        #expect(launch.phase == .ready)
        #expect(!launch.onboardingCompletionPending)
        #expect(try await runtime.environment.contacts.fetchAll().filter {
            $0.systemContactRef == Self.systemContact.identifier
        }.count == 1)
        #expect(try await profile.fetch().onboardingCompletedAt == Self.now)
        #expect(await profile.saveCount() == 2)
        // The import ran once (the rows above are not duplicated). The second
        // read of the store is the reconcile that a successful Finish setup runs.
        #expect(await source.counts().fetches == 2)
    }

    @Test("Double-tapping continue starts one profile save")
    func doubleContinueTapStartsOneSave() async throws {
        let profile = BlockingRecoveryProfileRepository(profile: Self.startedTrialProfile)
        let source = RecoveryContactsSource(status: .denied)
        let launch = coordinator(runtime: runtime(profile: profile), source: source)
        await launch.start()

        let firstTap = Task { await launch.continueWithoutContacts() }
        await profile.waitUntilSaveStarts()
        await launch.continueWithoutContacts()
        await profile.finishSave()
        await firstTap.value

        #expect(launch.phase == .ready)
        #expect(await profile.saveCount() == 1)
    }

    @Test("An undecodable stored contact offers browse-only recovery")
    func corruptStoredContactCanContinueWithoutContacts() async throws {
        let base = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let corruptContact = Contact(
            systemContactRef: "corrupt-stored-contact",
            displayName: "Corrupt Stored Contact"
        )
        let contacts = StubContactRepository.failing([corruptContact])
        let environment = AppEnvironment(
            contacts: contacts,
            groups: base.groups,
            reminders: base.reminders,
            interactions: base.interactions,
            window: base.window,
            profile: base.profile
        )
        let source = RecoveryContactsSource(
            status: .authorized,
            contacts: [Self.systemContact]
        )
        let launch = coordinator(environment: environment, source: source)

        await launch.start()

        #expect(launch.phase == .onboarding)
        #expect(launch.statusMessage != nil)
        #expect(launch.canContinueWithoutContacts)
        #expect(!launch.isImporting)
        let runtime = try #require(launch.runtime)
        #expect(try await runtime.environment.profile.fetch().onboardingCompletedAt == nil)
        #expect(await source.counts() == .init(current: 2, requests: 0, fetches: 1))
        #expect(await contacts.storedCount() == 1)

        await launch.continueWithoutContacts()

        #expect(launch.phase == .ready)
        #expect(try await runtime.environment.profile.fetch().onboardingCompletedAt == Self.now)
    }

    func coordinator(
        runtime: AppRuntime,
        source: any ContactsSource
    ) -> AppLaunchCoordinator {
        AppLaunchCoordinator(
            dependencies: .init(
                makeRuntime: { runtime },
                contactsSource: source,
                clock: { Self.now }
            )
        )
    }

    func coordinator(
        environment: AppEnvironment,
        source: any ContactsSource
    ) -> AppLaunchCoordinator {
        AppLaunchCoordinator(
            dependencies: .init(
                makeRuntime: {
                    try await AppRuntime.makeProduction(environment: environment)
                },
                contactsSource: source,
                clock: { Self.now }
            )
        )
    }

    func runtime(profile: any UserProfileRepository) -> AppRuntime {
        let base = AppEnvironment.makeMock(now: Self.now)
        let environment = AppEnvironment(
            contacts: base.contacts,
            groups: base.groups,
            reminders: base.reminders,
            interactions: base.interactions,
            window: base.window,
            profile: profile
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Etc/UTC") ?? .current
        return AppRuntime(
            environment: environment,
            window: MockRepositories.defaultWindow,
            userCalendar: calendar,
            clock: { Self.now },
            occasions: { _ in [] },
            notifications: nil
        )
    }

    static let startedTrialProfile = UserProfile(
        entitlementTier: .trial,
        entitlementRefreshedAt: now,
        trialStartedAt: now
    )

    static let systemContact = SystemContact(
        identifier: "recovery-contact",
        givenName: "Leia",
        familyName: "Organa",
        phoneNumbers: ["+1 555 010 2000"],
        emailAddresses: ["leia@example.com"]
    )
}

private enum LaunchRecoveryTestError: Error {
    case saveFailed
}

actor RecoveryContactsSource: ContactsSource {
    struct Counts: Equatable {
        let current: Int
        let requests: Int
        let fetches: Int
    }

    private let status: ContactsAuthorizationStatus
    private let contacts: [SystemContact]
    private var currentCount = 0
    private var requestCount = 0
    private var fetchCount = 0

    init(status: ContactsAuthorizationStatus, contacts: [SystemContact] = []) {
        self.status = status
        self.contacts = contacts
    }

    func currentAuthorization() async -> ContactsAuthorizationStatus {
        currentCount += 1
        return status
    }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        requestCount += 1
        return status
    }

    func fetchAllContacts() async throws -> [SystemContact] {
        fetchCount += 1
        return contacts
    }

    func counts() -> Counts {
        .init(current: currentCount, requests: requestCount, fetches: fetchCount)
    }
}

private actor CancellableRecoveryRuntimeFactory {
    private let environment: AppEnvironment
    private var attempts = 0
    private var firstAttemptStarted = false
    private var firstAttemptWaiter: CheckedContinuation<Void, Never>?
    private var firstAttemptGate: CheckedContinuation<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func makeRuntime() async throws -> AppRuntime {
        attempts += 1
        if attempts == 1 {
            firstAttemptStarted = true
            firstAttemptWaiter?.resume()
            firstAttemptWaiter = nil
            await withCheckedContinuation { continuation in
                firstAttemptGate = continuation
            }
        }
        return try await AppRuntime.makeProduction(environment: environment)
    }

    func waitUntilFirstAttemptStarts() async {
        guard !firstAttemptStarted else { return }
        await withCheckedContinuation { continuation in
            firstAttemptWaiter = continuation
        }
    }

    func finishFirstAttempt() {
        firstAttemptGate?.resume()
        firstAttemptGate = nil
    }

    func attemptCount() -> Int { attempts }
}

actor RetryingRecoveryProfileRepository: UserProfileRepository {
    private var profile: UserProfile
    private var failuresRemaining: Int
    private var saves = 0

    init(profile: UserProfile, failuresRemaining: Int) {
        self.profile = profile
        self.failuresRemaining = failuresRemaining
    }

    func fetch() async throws -> UserProfile { profile }

    func save(_ profile: UserProfile) async throws {
        saves += 1
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw LaunchRecoveryTestError.saveFailed
        }
        self.profile = profile
    }

    func saveCount() -> Int { saves }
}

actor BlockingRecoveryProfileRepository: UserProfileRepository {
    private var profile: UserProfile
    private var saves = 0
    private var saveStarted = false
    private var saveStartWaiter: CheckedContinuation<Void, Never>?
    private var saveFinishWaiter: CheckedContinuation<Void, Never>?

    init(profile: UserProfile) {
        self.profile = profile
    }

    func fetch() async throws -> UserProfile { profile }

    func save(_ profile: UserProfile) async throws {
        saves += 1
        saveStarted = true
        saveStartWaiter?.resume()
        saveStartWaiter = nil
        await withCheckedContinuation { continuation in
            saveFinishWaiter = continuation
        }
        self.profile = profile
    }

    func waitUntilSaveStarts() async {
        guard !saveStarted else { return }
        await withCheckedContinuation { continuation in
            saveStartWaiter = continuation
        }
    }

    func finishSave() {
        saveFinishWaiter?.resume()
        saveFinishWaiter = nil
    }

    func saveCount() -> Int { saves }
}

private actor BlockingRecoveryRequestContactsSource: ContactsSource {
    struct Counts: Equatable {
        let current: Int
        let requests: Int
        let fetches: Int
    }

    private let contacts: [SystemContact]
    private var status: ContactsAuthorizationStatus = .notDetermined
    private var requestStarted = false
    private var requestStartWaiter: CheckedContinuation<Void, Never>?
    private var requestFinishWaiter: CheckedContinuation<Void, Never>?
    private var currentCount = 0
    private var requestCount = 0
    private var fetchCount = 0

    init(contacts: [SystemContact]) {
        self.contacts = contacts
    }

    func currentAuthorization() async -> ContactsAuthorizationStatus {
        currentCount += 1
        return status
    }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        requestCount += 1
        requestStarted = true
        requestStartWaiter?.resume()
        requestStartWaiter = nil
        await withCheckedContinuation { continuation in
            requestFinishWaiter = continuation
        }
        status = .authorized
        return status
    }

    func fetchAllContacts() async throws -> [SystemContact] {
        fetchCount += 1
        return contacts
    }

    func waitUntilRequestStarts() async {
        guard !requestStarted else { return }
        await withCheckedContinuation { continuation in
            requestStartWaiter = continuation
        }
    }

    func finishRequest() {
        requestFinishWaiter?.resume()
        requestFinishWaiter = nil
    }

    func counts() -> Counts {
        .init(current: currentCount, requests: requestCount, fetches: fetchCount)
    }
}
