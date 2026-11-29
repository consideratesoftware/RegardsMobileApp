import Foundation
import Observation

/// The live entitlement state (ARCHITECTURE.md §4, §7). The tier is derived on
/// every refresh from `Billing` and the profile's trial start; it is never
/// written back to `UserProfile`.
///
/// Invariants:
/// 1. `isLocked` is true for a tier that was read as `free`, and for a
///    trial whose end has passed on the store's clock (the app was suspended
///    when it ended, and no refresh has applied yet). An unread store, a
///    failed profile read, or a failed StoreKit read never locks; a failed
///    read keeps the last applied tier, except that an owned lifetime unlock
///    applies without the profile.
/// 2. Only the most recently started refresh applies its result, so a slow
///    launch read can't undo a purchase that a later refresh saw.
/// 3. Tips never change the tier.
/// 4. Every lock decision reads `isLocked`, and `allowsChange()` is the only
///    write gate. To make the lock stricter or lighter, change these 2
///    members.
///
/// Main-actor isolated because SwiftUI observes it and `Billing` is
/// main-actor.
@Observable
@MainActor
final class EntitlementStore {
    /// Nil until the first refresh applies.
    private(set) var tier: EntitlementTier?
    /// Nil while the tier is unread or the trial start is unknown.
    private(set) var trialEndsAt: Date?
    /// Whole days left in the trial, read with the store's clock at the last
    /// refresh. Nil while the tier is unread or the trial start is unknown.
    private(set) var trialDaysLeft: Int?
    private(set) var ownedProductIDs: Set<String> = []
    var isPaywallPresented = false

    var isLocked: Bool {
        tier == .free || (tier == .trial && (trialEndsAt.map { $0 <= clock() } ?? false))
    }

    /// The write gate (invariant 4). True when unlocked. While locked it
    /// presents the paywall and returns false, so the caller writes nothing.
    func allowsChange() -> Bool {
        guard isLocked else { return true }
        isPaywallPresented = true
        return false
    }

    /// The VoiceOver label of a control that opens the paywall while locked.
    nonisolated static func lockedLabel(_ title: String) -> String {
        "\(title). Unlock to change."
    }

    /// The VoiceOver hint of a control that opens the paywall while locked.
    nonisolated static let lockedHint = "Opens the unlock screen."

    @ObservationIgnored private let billing: any Billing
    @ObservationIgnored private let profile: any UserProfileRepository
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(
        billing: any Billing,
        profile: any UserProfileRepository,
        clock: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.billing = billing
        self.profile = profile
        self.clock = clock
        self.sleep = sleep
    }

    /// Refreshes once, then listens to transaction updates for the life of
    /// the store. A second call only refreshes. StoreKit re-delivers
    /// unfinished transactions when the listener starts.
    func start() async {
        if listener == nil {
            let updates = billing.transactionUpdates()
            listener = Task { [weak self] in
                for await _ in updates {
                    await self?.refresh()
                }
            }
        }
        await refresh()
    }

    /// Returns the tier this read computed, even when a newer refresh started
    /// meanwhile and this one doesn't apply it (invariant 2). Nil when the
    /// profile read failed and no lifetime unlock is owned. The notification
    /// gate decides on this value, because the newer refresh may still be
    /// running.
    @discardableResult
    func refresh() async -> EntitlementTier? {
        generation += 1
        let current = generation
        let owned = await billing.ownedProductIDs()
        let firstDownload = await billing.firstDownloadDate()
        let ownsLifetime = owned.contains(BillingProductID.lifetime)
        let profileStart: Date?
        do {
            profileStart = try await profile.fetch().trialStartedAt
        } catch {
            // Invariant 1: keep the last applied tier. The next scene
            // activation or transaction update tries again. An owned
            // lifetime unlock doesn't need the profile, so it still applies.
            guard ownsLifetime else { return nil }
            if current == generation {
                tier = .lifetime
                ownedProductIDs = owned
            }
            return .lifetime
        }
        let start = Entitlement.trialStart(profile: profileStart, firstDownload: firstDownload)
        let now = clock()
        let read = Entitlement.tier(
            ownsLifetime: ownsLifetime,
            trialStart: start,
            now: now
        )
        guard current == generation else { return read }
        tier = read
        trialEndsAt = start.map(Entitlement.trialEnd)
        trialDaysLeft = start.map { Entitlement.trialDaysLeft(start: $0, now: now) }
        ownedProductIDs = owned
        return read
    }

    /// While the tier is trial, refreshes each time the day count drops and
    /// when the trial ends, so a trial that ends while the app stays in the
    /// foreground locks on time. Returns when the tier leaves trial or the
    /// task is cancelled. The wait is at least 1 s, so a refresh whose
    /// profile read keeps failing can't spin.
    func refreshAtTrialDeadlines() async {
        while tier == .trial, let end = trialEndsAt, let daysLeft = trialDaysLeft {
            let remaining = end.timeIntervalSince(clock())
            let wait = max(1, remaining - Double(max(daysLeft - 1, 0)) * 86_400)
            do {
                try await sleep(.seconds(wait))
            } catch {
                return
            }
            await refresh()
        }
    }

    /// The products the paywall and the tips show. Throws when the App Store
    /// can't load them.
    func products(_ ids: [String]) async throws -> [BillingProduct] {
        try await billing.products(ids)
    }

    func purchase(_ id: String) async -> PurchaseOutcome {
        let outcome = await billing.purchase(id)
        await refresh()
        return outcome
    }

    func restore() async -> RestoreOutcome {
        let outcome = await billing.restore()
        await refresh()
        return outcome
    }

    func requestPaywall() {
        isPaywallPresented = true
    }
}
