import Foundation

/// The entitlement store's owner (TF-14 part 2, ARCHITECTURE.md §4). The
/// coordinator owns the store, not the tab root, because a notification
/// action on a cold launch is handled as soon as `phase` turns `.ready`,
/// before the tab root exists. Split from `AppLaunchCoordinator.swift` to
/// keep that file under the lint length limit.
///
/// Main-actor isolated with the rest of the coordinator; `EntitlementStore`
/// and `Billing` are main-actor too.
extension AppLaunchCoordinator {
    /// Sets the launch's billing. The DEBUG mock launch already has its
    /// runtime, so its store is built here; every other launch builds the
    /// store in `start()` once the runtime exists.
    func attach(billing: (any Billing)?) {
        self.billing = billing
        if let runtime { makeEntitlementStore(for: runtime) }
    }

    /// Nil billing gives no store, so the tab root and Settings show today's
    /// UI. The store reads the trial start from the runtime's profile and
    /// uses the runtime's clock, the same clock every screen uses.
    func makeEntitlementStore(for runtime: AppRuntime) {
        entitlement = billing.map {
            EntitlementStore(billing: $0, profile: runtime.environment.profile, clock: runtime.clock)
        }
    }

    /// A Caught up or Snooze from a notification while locked writes nothing.
    /// It becomes a plain tap on the same contact, and the paywall opens over
    /// it. A plain tap is never changed.
    ///
    /// The store is read first when its tier is unread (a cold launch) or is
    /// a trial whose end has passed (the app was suspended when it ended).
    /// The decision uses the tier that read returned, because a newer
    /// refresh (the tab root's first read) can start meanwhile and stop this
    /// one from being applied. An unknown tier never locks.
    func lockedActionOpensInstead(_ action: NotificationAction) async -> NotificationAction {
        let contactId: UUID
        switch action {
        case .caughtUp(let id), .snooze(let id):
            contactId = id
        case .opened:
            return action
        }
        guard let store = entitlement, let runtime else { return action }
        var readTier: EntitlementTier?
        let trialHasEnded = store.tier == .trial && (store.trialEndsAt.map { $0 <= runtime.clock() } ?? false)
        if store.tier == nil || trialHasEnded {
            readTier = await store.refresh()
        }
        let isLocked = store.isLocked || (readTier == .free && store.tier != .lifetime)
        guard isLocked else { return action }
        store.requestPaywall()
        return .opened(contactId)
    }
}
