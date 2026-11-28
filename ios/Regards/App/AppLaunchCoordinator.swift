import Foundation
import Observation

/// Owns the one-time transition from the launch screen into the persisted app
/// runtime. The coordinator keeps database and permission work out of SwiftUI
/// views while exposing each recoverable launch state explicitly.
@Observable @MainActor
final class AppLaunchCoordinator {
    enum Phase: Equatable {
        case loading
        case onboarding
        case ready
        case failed
    }

    struct Dependencies: Sendable {
        let makeRuntime: @Sendable () async throws -> AppRuntime
        let contactsSource: any ContactsSource
        let clock: @Sendable () -> Date
        /// Round 11: persists `ContactsReconciler`'s archive-debounce state
        /// across launches — see `MissingContactRefStore`'s doc comment for
        /// why in-memory-only state (rounds 9–10) wasn't enough.
        let missingContactRefStore: MissingContactRefStore
        /// Permission state and notification actions (TF-06). Nil means no
        /// Settings notifications section and no action consumer, which is
        /// what every test that doesn't care about notifications gets.
        let notifications: (any NotificationScheduling)?
        /// False in `production()` until TF-07e slice 4 schedules requests.
        let offersNotificationStep: Bool

        /// Explicit, not relying on the synthesized memberwise init to pick
        /// up `missingContactRefStore`'s default: it defaults to
        /// `.ephemeral()` (a throwaway temp-directory store) here so every
        /// existing `Dependencies(makeRuntime:contactsSource:clock:)` call
        /// site that doesn't care about cross-launch persistence keeps
        /// compiling unchanged; `production()` below passes
        /// `.applicationSupport()` explicitly. `notifications` defaults to
        /// nil for the same reason.
        init(
            makeRuntime: @escaping @Sendable () async throws -> AppRuntime,
            contactsSource: any ContactsSource,
            clock: @escaping @Sendable () -> Date,
            missingContactRefStore: MissingContactRefStore = .ephemeral(),
            notifications: (any NotificationScheduling)? = nil,
            offersNotificationStep: Bool = true
        ) {
            self.makeRuntime = makeRuntime
            self.contactsSource = contactsSource
            self.clock = clock
            self.missingContactRefStore = missingContactRefStore
            (self.notifications, self.offersNotificationStep) = (notifications, offersNotificationStep)
        }
    }

    private(set) var phase: Phase
    private(set) var runtime: AppRuntime?
    private(set) var isImporting = false
    private(set) var statusMessage: String?
    private(set) var canContinueWithoutContacts = false
    private(set) var onboardingCompletionPending = false
    /// TF-11. Derived by `start()` on every launch, never persisted. Not
    /// `private(set)`: AppLaunchCoordinator+Onboarding.swift sets it.
    var onboardingStep: OnboardingStep = .concept
    /// The import that reached `.starter` ran under limited Contacts access.
    private(set) var starterAccessIsLimited = false

    /// Backing storage for `reconciliationCount`/`reconciliationCoalesceCount`
    /// below. Nested and `private` on purpose, unlike the file-split
    /// properties further down: `AppLaunchCoordinator+Reconciliation.swift`
    /// can only advance these counts through `recordReconciliationPass()` /
    /// `recordReconciliationCoalesce()`, never assign them directly. Kept as
    /// a plain (non-`@ObservationIgnored`) stored property so reads through
    /// the computed properties below still register with `@Observable`
    /// tracking — `RootView` depends on that to re-render `RegardsTabRoot`
    /// with a fresh `reconciliationGeneration` after every pass.
    private struct ReconciliationCounters {
        var passes = 0
        var coalesces = 0
    }
    private var reconciliationCounters = ReconciliationCounters()

    /// Completed reconciliation passes (launch + foreground + store-change).
    /// `AllContactsScreen` reloads when this changes (via `RootView` →
    /// `RegardsTabRoot`'s `reconciliationGeneration`); tests also await a
    /// specific pass deterministically instead of sleeping.
    var reconciliationCount: Int { reconciliationCounters.passes }
    /// Incremented each time a trigger arrived while a pass was already in
    /// flight and coalesced into it instead of starting a concurrent one
    /// (fix 9). Test-only signal, same role as `reconciliationCount`.
    var reconciliationCoalesceCount: Int { reconciliationCounters.coalesces }

    /// Called only from `AppLaunchCoordinator+Reconciliation.swift`.
    func recordReconciliationPass() {
        reconciliationCounters.passes += 1
    }

    /// Called only from `AppLaunchCoordinator+Reconciliation.swift`.
    func recordReconciliationCoalesce() {
        reconciliationCounters.coalesces += 1
    }

    /// Backing storage for `handledNotificationActionCount`, private for the
    /// same reason as `ReconciliationCounters`: the Notifications split can
    /// only advance it through `recordHandledNotificationAction()`.
    private var handledNotificationActions = 0

    /// Notification actions `handleNotificationAction` has finished with,
    /// whether applied, ignored as ineligible, or dropped. Test-only signal:
    /// tests await a specific count instead of yielding a guessed number of
    /// times.
    var handledNotificationActionCount: Int { handledNotificationActions }

    /// Called only from `AppLaunchCoordinator+Notifications.swift`.
    func recordHandledNotificationAction() {
        handledNotificationActions += 1
    }

    /// Set by `beginObservingContactStoreChanges` when a `CNContactStoreDidChange`
    /// notification arrives while `runtime` is `nil` (e.g. mid-`retry()`) — see
    /// that method's guard. `continue`-ing past it there would drop the
    /// notification for good; this flag lets `start()` replay it into exactly
    /// one reconciliation pass once a runtime exists again, instead of the
    /// change sitting unaddressed until some unrelated later trigger.
    @ObservationIgnored var pendingStoreChangeReplay = false

    // Not `private`: AppLaunchCoordinator+Reconciliation.swift reads/writes
    // these across the file split (see that file's header comment). Still
    // `internal`, i.e. module-scoped like everything else in this app
    // target — never exposed outside `AppLaunchCoordinator` itself in
    // practice, just not enforced by the compiler across the split. Unlike
    // the counters above, nothing outside the coordinator reads these, so
    // there's no external write-protection guarantee to restore.
    @ObservationIgnored let dependencies: Dependencies?
    /// `dependencies.notifications`, or the DEBUG mock launch's fake, which
    /// has no `Dependencies`. Read through `notifications` (+Notifications).
    @ObservationIgnored let notificationSeam: (any NotificationScheduling)?
    /// The single consumer of `notifications.actions`, started once per
    /// process (AppLaunchCoordinator+Notifications.swift).
    @ObservationIgnored var notificationActionTask: Task<Void, Never>?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var onboardingActionGeneration = 0
    @ObservationIgnored var changeObservationTask: Task<Void, Never>?
    /// Non-nil while a reconciliation pass is in flight — the "isReconciling"
    /// gate. A concurrent trigger joins this task instead of starting a
    /// second pass.
    @ObservationIgnored var reconciliationTask: Task<Void, Never>?
    /// Set by a trigger that arrived while `reconciliationTask` was already
    /// running; the in-flight loop checks this after each pass and runs
    /// exactly one more before clearing `reconciliationTask`, coalescing any
    /// number of overlapping triggers into at most one extra pass.
    @ObservationIgnored var reconciliationPending = false
    /// `ContactsReconciler.Result.missingRefs` from the most recent pass —
    /// fed back in as the next call's `previouslyMissingRefs:` so a ref
    /// still missing on a later `.authorized` pass, at least
    /// `ContactsReconciler.archiveDebounceFloor` after it was first seen
    /// missing, archives on that pass (round 9 + round 10 time floor,
    /// ARCHITECTURE.md §7/§21). `ContactsReconciler` itself is reconstructed
    /// fresh every pass and holds no state between calls; this is that
    /// state, mirrored to `Dependencies.missingContactRefStore` (round 11)
    /// so it survives a relaunch — in-memory-only meant the required two
    /// passes almost never both landed inside one process lifetime, so a
    /// genuine deletion effectively never archived. Loaded once in
    /// `start()`, unconditionally overwritten *and re-persisted* after
    /// every pass (see `AppLaunchCoordinator+Reconciliation.swift`),
    /// including a `.limited` or failed one — those return an empty
    /// `missingRefs` (the sweep never runs), which resets this and means
    /// the sequence has to restart cleanly rather than treat a `.limited`
    /// interruption as still "consecutive".
    @ObservationIgnored var previouslyMissingContactRefs: [String: Date] = [:]

    init(dependencies: Dependencies) {
        self.phase = .loading
        self.dependencies = dependencies
        self.notificationSeam = dependencies.notifications
    }

#if DEBUG
    init(dependencies: Dependencies, testingPhase: Phase) {
        self.phase = testingPhase
        self.dependencies = dependencies
        self.notificationSeam = dependencies.notifications
        self.didStart = true
    }
#endif

    /// Not `private`: `AppLaunchCoordinator+DebugLaunch.swift` calls this
    /// across the file split (see that file's header comment).
    /// Born `.loading`: `start()` runs the scheduling pass first, then flips
    /// to `.ready`, so the tab root's first load already sees the rows the
    /// pass writes (the seed cast's birthday and anniversary).
    init(mockRuntime: AppRuntime, notifications: (any NotificationScheduling)?) {
        self.phase = .loading
        self.runtime = mockRuntime
        self.dependencies = nil
        self.notificationSeam = notifications
        self.didStart = true
    }

    deinit {
        changeObservationTask?.cancel()
        reconciliationTask?.cancel()
        notificationActionTask?.cancel()
    }

    static func production() -> AppLaunchCoordinator {
        AppLaunchCoordinator(
            dependencies: Dependencies(
                makeRuntime: {
                    let environment = try await Task.detached(priority: .userInitiated) {
                        try ProductionRepositoryFactory.makeFileBackedEnvironment()
                    }.value
                    return try await AppRuntime.makeProduction(
                        environment: environment,
                        notifications: UserNotificationsAdapter.shared
                    )
                },
                contactsSource: CNContactsSource(),
                clock: { Date() },
                // `try?` + `.ephemeral()` fallback, not `production()`
                // itself becoming `throws`: Application Support being
                // unavailable is exceptionally rare, and this state is
                // disposable debounce plumbing (see `MissingContactRefStore`'s
                // doc comment) — degrading to "doesn't persist across
                // launches this session" is far better than the app
                // refusing to launch over it.
                missingContactRefStore: (try? MissingContactRefStore.applicationSupport())
                    ?? MissingContactRefStore.ephemeral(),
                notifications: UserNotificationsAdapter.shared,
                offersNotificationStep: false
            )
        )
    }

    // `configuredForCurrentProcess()` (the DEBUG launch-argument factory)
    // lives in AppLaunchCoordinator+DebugLaunch.swift.

    func start() async {
        guard !didStart, let dependencies else {
            // No launch body runs here: the DEBUG mock launch, or a
            // coordinator whose phase was set without one. The mock launch's
            // only step is the scheduling pass, before `.ready` (see
            // `init(mockRuntime:)`). Any other phase is already decided (DEBUG
            // `testingPhase: .loading` excepted) unless another `start()` is
            // still loading, which starts the consumer itself when it finishes.
            if dependencies == nil, phase == .loading, let runtime {
                await runSchedulingPass(runtime: runtime)
                phase = .ready
            }
            if phase != .loading { beginConsumingNotificationActions() }
            return
        }
        didStart = true
        // Every exit below, the failure paths included, has decided `phase`
        // by now, so the consumer judges a buffered action against it. An
        // action that arrives on the launch-failure screen is dropped there,
        // not applied after a later `retry()`. The `.ready` and `.onboarding`
        // branches also start it early, before their long awaits.
        defer { beginConsumingNotificationActions() }
        phase = .loading
        statusMessage = nil
        // Round 11: load before the first reconcile pass below, so it has
        // whatever the *previous* process launch last persisted, not an
        // empty map every single time.
        previouslyMissingContactRefs = dependencies.missingContactRefStore.load()

        do {
            let runtime = try await dependencies.makeRuntime()
            try Task.checkCancellation()
            var profile = try await runtime.environment.profile.fetch()
            try Task.checkCancellation()
            let now = dependencies.clock()
            if profile.trialStartedAt == nil {
                profile.trialStartedAt = now
                if profile.entitlementTier == .free {
                    profile.entitlementTier = .trial
                    profile.entitlementRefreshedAt = now
                }
                try await runtime.environment.profile.save(profile)
                try Task.checkCancellation()
            }

            self.runtime = runtime
            // A store-change notification arriving while `runtime` was `nil`
            // (see `pendingStoreChangeReplay`'s doc comment) gets exactly one
            // catch-up pass now that there's a runtime to run it against.
            await replayPendingStoreChangeIfNeeded(runtime: runtime, dependencies: dependencies)
            guard profile.onboardingCompletedAt == nil else {
                // Subscribe *before* the launch reconcile below, not after:
                // that reconcile can run long (up to a full Contacts
                // enumeration, moved off the cooperative pool by R25), and a
                // CNContactStoreDidChange landing during it must be caught by
                // the listener rather than lost until the next foreground.
                // Flipping `phase` first still means the tab root appears
                // immediately — neither of these delays that.
                phase = .ready
                beginConsumingNotificationActions()
                beginObservingContactStoreChanges(dependencies: dependencies)
                await reconcileNow(runtime: runtime, dependencies: dependencies)
                // After the reconcile, so the pass sees this launch's contacts.
                await runSchedulingPass(runtime: runtime)
                return
            }

            let actionGeneration = onboardingActionGeneration
            let authorization = await dependencies.contactsSource.currentAuthorization()
            // Splash stays up through the read, so a resumed launch never shows the concept screen.
            if phase == .loading { phase = .onboarding }
            beginConsumingNotificationActions()
            guard phase == .onboarding,
                  !isImporting,
                  onboardingActionGeneration == actionGeneration else { return }
            try Task.checkCancellation()
            if authorization != .notDetermined { onboardingStep = .contacts }
            switch authorization {
            case .authorized, .limited:
                starterAccessIsLimited = authorization == .limited
                await importAuthorizedContacts(runtime: runtime, dependencies: dependencies)
            case .denied, .restricted:
                statusMessage = "Contacts access isn't available. You can continue without importing."
                canContinueWithoutContacts = true
            case .notDetermined:
                break
            }
        } catch is CancellationError {
            runtime = nil
            statusMessage = "Regards couldn't finish opening its local data. Try again."
            phase = .failed
        } catch {
            statusMessage = "Regards couldn't open its local data. Try again."
            phase = .failed
        }
    }

    func retry() async {
        guard phase == .failed || (phase == .ready && runtime == nil) else { return }
        phase = .loading
        didStart = false
        runtime = nil
        await start()
    }

    func requestContactsAndImport() async {
        guard let runtime, let dependencies, !isImporting else { return }
        onboardingActionGeneration &+= 1
        isImporting = true
        statusMessage = nil
        canContinueWithoutContacts = false
        onboardingCompletionPending = false
        defer { isImporting = false }

        let result: ContactsImporter.Result
        do {
            let status = try await dependencies.contactsSource.requestAccess()
            guard status == .authorized || status == .limited else {
                statusMessage = "Contacts access wasn't granted. You can continue without importing."
                canContinueWithoutContacts = true
                return
            }
            starterAccessIsLimited = status == .limited

            let importer = ContactsImporter(
                source: dependencies.contactsSource,
                repo: runtime.environment.contacts,
                clock: dependencies.clock
            )
            result = try await importer.runFirstLaunchImport()
        } catch {
            statusMessage = Self.importFailureMessage
            canContinueWithoutContacts = true
            return
        }
        guard !Self.importEffectivelyFailed(result) else {
            statusMessage = Self.importFailureMessage
            canContinueWithoutContacts = true
            return
        }

        await advanceAfterImport()
    }

    func continueWithoutContacts() async {
        guard let runtime, let dependencies, !isImporting else { return }
        onboardingActionGeneration &+= 1
        isImporting = true
        defer { isImporting = false }

        let wasPending = onboardingCompletionPending
        do {
            try await completeOnboarding(runtime: runtime, clock: dependencies.clock)
            // After the starter step, reconcile once for Contacts changed meanwhile.
            if wasPending { await reconcileNow(runtime: runtime, dependencies: dependencies) }
        } catch {
            statusMessage = onboardingCompletionPending
                ? Self.postImportCompletionFailureMessage
                : "Regards couldn't save onboarding progress. Try again."
            canContinueWithoutContacts = true
        }
    }

    private func completeOnboarding(
        runtime: AppRuntime,
        clock: @Sendable () -> Date
    ) async throws {
        var profile = try await runtime.environment.profile.fetch()
        profile.onboardingCompletedAt = clock()
        try await runtime.environment.profile.save(profile)
        statusMessage = nil
        canContinueWithoutContacts = false
        onboardingCompletionPending = false
        phase = .ready
        // Store-change and foreground triggers cover what changes from here on.
        if let dependencies {
            beginObservingContactStoreChanges(dependencies: dependencies)
        }
        await runSchedulingPass(runtime: runtime)
    }

    // Reconciliation triggers (`handleSceneActivation`, store-change
    // observation, single-flight coalescing) live in
    // AppLaunchCoordinator+Reconciliation.swift.

    /// Drains `pendingStoreChangeReplay` into exactly one reconciliation
    /// pass, now that `runtime` is set. A no-op when nothing was pending —
    /// which is the common case, since `beginObservingContactStoreChanges`
    /// only ever sets the flag if a notification arrives during the narrow
    /// window this coordinator has no runtime to reconcile against.
    private func replayPendingStoreChangeIfNeeded(
        runtime: AppRuntime,
        dependencies: Dependencies
    ) async {
        guard pendingStoreChangeReplay else { return }
        pendingStoreChangeReplay = false
        await reconcileNow(runtime: runtime, dependencies: dependencies)
    }

    private func importAuthorizedContacts(
        runtime: AppRuntime,
        dependencies: Dependencies
    ) async {
        guard !isImporting else { return }
        isImporting = true
        statusMessage = nil
        canContinueWithoutContacts = false
        onboardingCompletionPending = false
        defer { isImporting = false }

        let result: ContactsImporter.Result
        do {
            let importer = ContactsImporter(
                source: dependencies.contactsSource,
                repo: runtime.environment.contacts,
                clock: dependencies.clock
            )
            result = try await importer.runFirstLaunchImport()
        } catch {
            statusMessage = Self.importFailureMessage
            canContinueWithoutContacts = true
            return
        }
        guard !Self.importEffectivelyFailed(result) else {
            statusMessage = Self.importFailureMessage
            canContinueWithoutContacts = true
            return
        }

        await advanceAfterImport()
    }

    /// R35 made a single row's write failure non-throwing — logged and
    /// counted in `Result.failed` instead of aborting the pass — which is
    /// correct when the pass still imported *something*. But if every
    /// attempted row failed, `runFirstLaunchImport()` still returns
    /// normally with `imported == 0`, and silently completing onboarding
    /// on that result would leave All Contacts empty with no visible sign
    /// anything went wrong.
    ///
    /// `skipped == 0` is required too (round 10): a *resumed* import — one
    /// where most rows already exist from an earlier pass and only a
    /// straggler row fails this time — also has `imported == 0` (nothing
    /// new to write) but is not a failure at all, it's `runFirstLaunchImport`
    /// correctly recognizing already-imported rows and skipping them.
    /// `imported == 0 && failed > 0` alone can't tell that apart from "every
    /// row failed" on a fresh import; `skipped == 0` rules out the resumed
    /// case, since a fresh total failure never skips anything (there's
    /// nothing yet to have already imported).
    private static func importEffectivelyFailed(_ result: ContactsImporter.Result) -> Bool {
        result.failed > 0 && result.imported == 0 && result.skipped == 0
    }

    /// The starter step's Done and Skip (TF-11), through the "Finish setup"
    /// path. A failed save returns to the Contacts step's "Finish setup".
    func finishOnboarding() async {
        guard phase == .onboarding, onboardingStep.completesOnboarding, runtime != nil, !isImporting else { return }
        onboardingCompletionPending = true
        await continueWithoutContacts()
        if phase != .ready { onboardingStep = .contacts }
    }

    private static let importFailureMessage =
        "Regards couldn't finish importing contacts. Retry to resume, or continue without contacts."
    private static let postImportCompletionFailureMessage =
        "Contacts were imported, but Regards couldn't finish setup. Tap Finish setup to try again."
}
