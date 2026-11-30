import Foundation

/// Delete everything (TF-15, §10 item 7). Split from
/// `AppLaunchCoordinator.swift` at the lint length limit, so the onboarding
/// state it resets is internal rather than `private(set)`.
///
/// Lock exception: this never calls `EntitlementStore.allowsChange()`. A user
/// can always take their data and remove it, locked or not (owner brief
/// 2026-11-28; §14 PR32 row).
extension AppLaunchCoordinator {
    /// Erases the database, every OS notification, the archive-debounce
    /// sidecar, the occasion cache and any export file, then returns to the
    /// first onboarding step. The runtime, its database queue and its one
    /// `SchedulingPass` stay: a new runtime would open a second queue on the
    /// same file and void the pass lock (R59).
    ///
    /// Order: store-change observation stops and the reconcile in flight
    /// finishes, so no reconcile writes after the wipe (`handleSceneActivation`
    /// refuses while `isErasing`). The erase runs under the pass lock, so a
    /// run in flight finishes first. A database failure changes nothing: the
    /// call restarts observation, stays `.ready`, and returns false.
    /// Notifications are removed only after the database erase succeeds.
    func deleteEverything() async -> Bool {
        guard phase == .ready, !isErasing, let runtime, let dependencies,
              let data = runtime.environment.data else { return false }
        isErasing = true
        // Every exit clears it, so a later foreground reconcile, a grant's
        // pass and a second Delete everything all run again.
        defer { isErasing = false }
        changeObservationTask?.cancel()
        changeObservationTask = nil
        _ = await waitForReconciliation()

        let notifications = notificationSeam
        do {
            try await runtime.scheduler.erase {
                try await data.eraseAll()
                await notifications?.removeAll()
            }
        } catch {
            // The type only: an error can carry row or contact values.
            let errorType = String(describing: type(of: error))
            Self.deleteLog.error("delete everything failed: \(errorType, privacy: .public)")
            beginObservingContactStoreChanges(dependencies: dependencies)
            return false
        }

        previouslyMissingContactRefs = [:]
        do {
            try dependencies.missingContactRefStore.clear()
        } catch {
            // Its values are hashes only, and the next reconcile overwrites the file.
            let errorType = String(describing: type(of: error))
            Self.deleteLog.error("clearing the archive-debounce file failed: \(errorType, privacy: .public)")
        }
        await runtime.occasionStore?.reset()
        DataExportFile.temporary.remove()

        onboardingStep = .concept
        statusMessage = nil
        canContinueWithoutContacts = false
        onboardingCompletionPending = false
        starterAccessIsLimited = false
        onboardingActionGeneration &+= 1
        phase = .onboarding
        return true
    }

    /// State for Settings' Your data card. Nil without a runtime or a data
    /// repository, which hides the card. Erase is nil without dependencies
    /// (the DEBUG mock launch, whose onboarding could not run), which hides
    /// Delete everything. No side effects: `RootView`'s body calls this on
    /// every render, and the tab root keeps the first one.
    func makeDataControlsViewModel() -> DataControlsViewModel? {
        guard let runtime, let data = runtime.environment.data else { return nil }
        var erase: (@MainActor () async -> Bool)?
        if dependencies != nil {
            erase = { @MainActor [weak self] in await self?.deleteEverything() ?? false }
        }
        return DataControlsViewModel(data: data, clock: runtime.clock, erase: erase)
    }

    private static let deleteLog = FondestLogger.feature("AppLaunchCoordinator")
}
