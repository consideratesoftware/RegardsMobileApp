import Foundation

/// Reconciliation triggers (ARCHITECTURE.md §7 "Re-import & reconciliation",
/// PR21): foreground, `CNContactStoreDidChange`, and the single-flight pass
/// runner both of those (and `start()`'s launch-time call) share. Split from
/// `AppLaunchCoordinator.swift` to keep that file's primary type body under
/// the lint length limit — these members can't be `private` because of the
/// file split, but nothing outside `AppLaunchCoordinator` itself calls them
/// except `handleSceneActivation()`, which RootView calls on scene
/// activation and ContactsAccessViewModel calls through
/// makeContactsAccessViewModel() after a Settings grant.
extension AppLaunchCoordinator {
    /// Called when the scene becomes active again (app foregrounded). A
    /// no-op before the runtime is ready, while onboarding is still in
    /// progress, or while Delete everything runs, so no reconcile starts
    /// after it has waited for the one in flight.
    func handleSceneActivation() async {
        guard phase == .ready, !isErasing, let runtime, let dependencies else { return }
        await reconcileNow(runtime: runtime, dependencies: dependencies)
        await runSchedulingPass(runtime: runtime)
    }

    /// `runFull()` for the `.ready` triggers. Launch and retry (start()), foreground,
    /// and a Contacts store change each run it after their Contacts reconcile.
    /// Onboarding completion runs it inside completeOnboarding, before the
    /// post-starter reconcile; the DEBUG mock launch runs it with no reconcile
    /// (§9 "App launch/foreground"). A failure is logged, not shown. Writes the
    /// failed run made before it stopped may already have landed; the next
    /// trigger runs the pass again.
    ///
    /// The occasion refresh runs first and outside the pass lock (R66), so the
    /// pass reads cached occasions and Snooze or Caught up never waits on this
    /// refresh. Before the first read lands, each pass entry runs that read
    /// itself, still outside the lock (`OccasionStore.loadIfNeeded()`).
    func runSchedulingPass(runtime: AppRuntime) async {
        await runtime.occasionStore?.refresh()
        do {
            try await runtime.scheduler.runFull()
        } catch {
            // The type only: an error can carry row or contact values.
            let errorType = String(describing: type(of: error))
            Self.reconciliationLog.error("scheduling pass failed: \(errorType, privacy: .public)")
        }
    }

    func beginObservingContactStoreChanges(dependencies: Dependencies) {
        guard changeObservationTask == nil else { return }
        let stream = dependencies.contactsSource.changeNotifications()
        changeObservationTask = Task { [weak self] in
            for await _ in stream {
                guard let self else { return }
                guard let runtime = self.runtime else {
                    // No runtime to reconcile against right now (e.g. mid-
                    // `retry()`) — remember the notification instead of
                    // dropping it; `start()` replays it once `runtime` is
                    // set again (see `pendingStoreChangeReplay`).
                    self.pendingStoreChangeReplay = true
                    continue
                }
                await self.reconcileNow(runtime: runtime, dependencies: dependencies)
                // The reconcile can archive or untrack a contact (an iCloud
                // sync while the app is open), so the pass runs here too and
                // retires that contact's rows without waiting for a
                // foreground: future rows are cancelled and due rows are
                // marked fired. Only once `.ready`: onboarding's completion
                // runs its own pass. A replayed change is followed by
                // `start()`'s `.ready`-branch pass or, when onboarding is
                // incomplete at launch, by onboarding completion's pass.
                if self.phase == .ready {
                    await self.runSchedulingPass(runtime: runtime)
                }
            }
        }
    }

    /// Single-flight + coalesced: launch, foreground, and store-change can
    /// all try to trigger a pass around the same moment (e.g. a foreground
    /// racing the store-change notification it woke up to handle), and
    /// running `.reconcile()` concurrently against the same database wastes
    /// a full enumeration twice and turns a legitimate concurrent insert
    /// into a spurious UNIQUE-constraint "failed" count. `reconciliationTask`
    /// is the "isReconciling" gate: a caller that arrives while it's non-nil
    /// sets `reconciliationPending` and awaits that *same* in-flight task,
    /// which loops for exactly one more pass once the current one finishes
    /// instead of starting a second one — so every caller still sees a pass
    /// that started at-or-after its own trigger by the time it returns.
    func reconcileNow(runtime: AppRuntime, dependencies: Dependencies) async {
        if let inFlight = reconciliationTask {
            reconciliationPending = true
            recordReconciliationCoalesce()
            await inFlight.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runReconciliationPasses(runtime: runtime, dependencies: dependencies)
        }
        reconciliationTask = task
        await task.value
    }

    /// Waits for the reconciliation in flight, if any. True when one was
    /// running. The default channel row uses it so new contacts never keep a
    /// default the user just replaced.
    func waitForReconciliation() async -> Bool {
        guard let inFlight = reconciliationTask else { return false }
        await inFlight.value
        return true
    }

    private func runReconciliationPasses(runtime: AppRuntime, dependencies: Dependencies) async {
        repeat {
            reconciliationPending = false
            await performOneReconciliationPass(runtime: runtime, dependencies: dependencies)
        } while reconciliationPending
        reconciliationTask = nil
    }

    /// The user's stored default channel (R58). A failed profile read falls
    /// back to `.sms`, the schema default, so an import never stops on it.
    static func storedDefaultChannel(_ runtime: AppRuntime) async -> Channel {
        (try? await runtime.environment.profile.fetch().defaultChannel) ?? .sms
    }

    private func performOneReconciliationPass(runtime: AppRuntime, dependencies: Dependencies) async {
        let reconciler = ContactsReconciler(
            source: dependencies.contactsSource,
            repo: runtime.environment.contacts,
            defaultChannel: await Self.storedDefaultChannel(runtime),
            clock: dependencies.clock
        )
        // TF-10: an archive or unarchive can hand a group's face to another card, so the carry
        // compares against this read once the reconcile is done. `try?`: a failed read skips the
        // carry only, and the pass after the reconcile reads the same store, so it most likely fails too.
        let before = try? await runtime.environment.reminders.fetchSchedule()
        do {
            let result = try await reconciler.reconcile(previouslyMissingRefs: previouslyMissingContactRefs)
            previouslyMissingContactRefs = result.missingRefs
            Self.reconciliationLog.info("""
                reconciliation complete: imported=\(result.imported) refreshed=\(result.refreshed) \
                archived=\(result.archived) unarchived=\(result.unarchived) failed=\(result.failed)
                """)
        } catch {
            // No sweep ran this pass, so there's nothing newly-confirmed as
            // missing — reset rather than leave stale refs from a prior
            // pass sitting around waiting to be "confirmed" by an unrelated
            // later pass's coincidentally-overlapping miss.
            previouslyMissingContactRefs = [:]
            Self.reconciliationLog.error("reconciliation failed: \(error, privacy: .private)")
        }
        if let before {
            do {
                try await runtime.scheduler.carryCycles(since: before)
            } catch {
                // The type only: an error can carry row or contact values.
                let errorType = String(describing: type(of: error))
                Self.reconciliationLog.error("cycle carry after a reconcile failed: \(errorType, privacy: .public)")
            }
        }
        // Round 11: persist after *every* pass, success or failure alike —
        // both branches above already updated the in-memory map to
        // whatever's now authoritative, so this just mirrors that to disk
        // for the next process launch to pick up in `start()`.
        do {
            try dependencies.missingContactRefStore.save(previouslyMissingContactRefs)
        } catch {
            Self.reconciliationLog.error(
                "failed to persist archive-debounce state: \(error, privacy: .private)"
            )
        }
        recordReconciliationPass()
    }

    private static let reconciliationLog = RegardsLogger.feature("AppLaunchCoordinator")
}
