import Foundation
@testable import Fondest

/// Polls `condition` every 20 ms until it holds or `timeout` passes. StoreKit
/// delivers transaction updates on its own schedule, so a fixed sleep would
/// be either flaky or slow. Named apart from `waitUntil(maxYields:_:)`: with
/// the same name, a trailing-closure call resolves to the yield-count helper
/// and never waits on the clock.
@MainActor
func pollUntil(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20)) // A cancelled sleep only ends the wait early.
    }
    return condition()
}

/// A profile repository whose reads can be made to throw.
actor ScriptedProfileRepository: UserProfileRepository {
    private var profile: UserProfile
    private var fails = false

    init(trialStartedAt: Date?) {
        profile = UserProfile(entitlementTier: .trial, trialStartedAt: trialStartedAt)
    }

    func setFails(_ fails: Bool) { self.fails = fails }

    func fetch() async throws -> UserProfile {
        if fails { throw RepositoryFakeFailure() }
        return profile
    }

    func save(_ profile: UserProfile) async throws { self.profile = profile }
}

/// Wraps `DebugBilling` and parks the first `ownedProductIDs()` read on
/// `gate` after taking its snapshot, so a test can land a purchase and a
/// newer refresh while that stale read is still in flight.
@MainActor
final class GatedFirstReadBilling: Billing {
    let wrapped: DebugBilling
    let gate = AsyncGate()
    private var isFirstRead = true

    init(wrapped: DebugBilling) {
        self.wrapped = wrapped
    }

    func products(_ ids: [String]) async throws -> [BillingProduct] { try await wrapped.products(ids) }
    func purchase(_ id: String) async -> PurchaseOutcome { await wrapped.purchase(id) }
    func ownedProductIDs() async -> Set<String> {
        let snapshot = await wrapped.ownedProductIDs()
        if isFirstRead {
            isFirstRead = false
            await gate.wait()
        }
        return snapshot
    }
    func firstDownloadDate() async -> Date? { await wrapped.firstDownloadDate() }
    func restore() async -> RestoreOutcome { await wrapped.restore() }
    func transactionUpdates() -> AsyncStream<Void> { wrapped.transactionUpdates() }
}

/// A store over `DebugBilling` at `now`, read once, so `ended` is locked and
/// `trial` and `lifetime` are not. The trial start comes from the download
/// date. Returns the billing too, for a test that buys the unlock.
@MainActor
func lockedStore(
    _ scenario: DebugBilling.Scenario,
    now: Date
) async -> (store: EntitlementStore, billing: DebugBilling) {
    let billing = DebugBilling(entitlement: scenario, clock: { now })
    let store = EntitlementStore(
        billing: billing, profile: ScriptedProfileRepository(trialStartedAt: nil), clock: { now }
    )
    await store.refresh()
    return (store, billing)
}
