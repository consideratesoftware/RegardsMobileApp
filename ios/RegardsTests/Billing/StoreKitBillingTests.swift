import Foundation
import StoreKitTest
import Testing
@testable import Regards

/// Opt-in, because `xcodebuild test` on the iOS 26.5 simulator runtime (the
/// lane and CI runtime) never hands the `.storekit` file to `storekitd`
/// (Apple FB22237318). There every `SKTestSession` call logs
/// "Error saving configuration file" (SKInternalErrorDomain 3) and StoreKit
/// falls through to the sandbox, where `AppStore.sync()` waits for a sign-in
/// that never comes. Set `REGARDS_STOREKIT_TESTS=1` (from the command line,
/// `TEST_RUNNER_REGARDS_STOREKIT_TESTS=1`) on a runtime where local StoreKit
/// works.
let storeKitTestsEnabled = ProcessInfo.processInfo.environment["REGARDS_STOREKIT_TESTS"] == "1"

/// `StoreKitBilling`'s filter and restore decisions, without StoreKit, so
/// they run in the default suite where the StoreKit suite is skipped.
struct StoreKitBillingDecisionTests {
    // Mutation: drop the revocation check and a refunded user keeps lifetime.
    @Test("Only a verified, unrevoked entitlement counts")
    func onlyVerifiedUnrevokedEntitlementsCount() {
        #expect(StoreKitBilling.counts(isVerified: true, revocationDate: nil))
        #expect(!StoreKitBilling.counts(isVerified: true, revocationDate: Date(timeIntervalSince1970: 0)))
        #expect(!StoreKitBilling.counts(isVerified: false, revocationDate: nil))
    }

    @Test("Restore finds an owned lifetime even when the sync fails")
    func restoreOutcomeTable() {
        #expect(StoreKitBilling.restoreOutcome(ownsLifetime: true, syncFailed: false) == .restored)
        #expect(StoreKitBilling.restoreOutcome(ownsLifetime: true, syncFailed: true) == .restored)
        #expect(StoreKitBilling.restoreOutcome(ownsLifetime: false, syncFailed: false) == .nothingToRestore)
        #expect(StoreKitBilling.restoreOutcome(ownsLifetime: false, syncFailed: true) == .failed)
    }
}

/// The real `StoreKitBilling` against `Products.storekit` in a local
/// `SKTestSession` (ARCHITECTURE.md §13 StoreKit line). Serialized: the
/// session's transactions are shared by the whole process.
@MainActor
@Suite(
    .serialized,
    .enabled(if: storeKitTestsEnabled, "Local StoreKit testing is opt-in; see storeKitTestsEnabled"),
    .timeLimit(.minutes(1))
)
struct StoreKitBillingTests {
    let session: SKTestSession
    let now = Date()

    init() throws {
        session = try SKTestSession(contentsOf: BillingTestBundle.productsConfigurationURL())
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
    }

    /// Fails fast, instead of falling through to the sandbox, when the
    /// session didn't reach `storekitd`.
    private func requireLocalStoreKit() async throws {
        let products = try await StoreKitBilling().products([BillingProductID.lifetime])
        try #require(!products.isEmpty, "SKTestSession did not load Products.storekit")
    }

    private func store(trialStartedAt: Date?, profile: (any UserProfileRepository)? = nil) async throws
        -> EntitlementStore {
        try await requireLocalStoreKit()
        let repository = profile ?? MockRepositories().profile
        try await repository.save(UserProfile(entitlementTier: .trial, trialStartedAt: trialStartedAt))
        let now = now
        let store = EntitlementStore(billing: StoreKitBilling(), profile: repository, clock: { now })
        await store.start()
        return store
    }

    private var expired: Date { now - Entitlement.trialLength }

    private func transaction(_ productID: String) throws -> SKTestTransaction {
        try #require(session.allTransactions().last { $0.productIdentifier == productID })
    }

    @Test("All 4 products load with their display prices")
    func productsLoadFromTheConfiguration() async throws {
        let products = try await StoreKitBilling().products(BillingProductID.all)
        let prices = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0.displayPrice) })
        #expect(prices.count == 4)
        #expect(prices[BillingProductID.lifetime]?.contains("4.99") == true)
        #expect(prices[BillingProductID.tipCoffee]?.contains("2.99") == true)
        #expect(prices[BillingProductID.tipThanks]?.contains("6.99") == true)
        #expect(prices[BillingProductID.tipFeature]?.contains("14.99") == true)
        #expect(products.first { $0.id == BillingProductID.lifetime }?.displayName == "Lifetime access")
    }

    @Test("With no purchase, the trial ends 7 days after it starts")
    func trialExpiresWithoutPurchase() async throws {
        let ended = try await store(trialStartedAt: expired)
        #expect(ended.tier == .free)
        let lastSecond = try await store(trialStartedAt: expired + 1)
        #expect(lastSecond.tier == .trial)
    }

    @Test("Buying lifetime unlocks an expired trial")
    func purchaseUnlocks() async throws {
        let store = try await store(trialStartedAt: expired)
        #expect(store.tier == .free)
        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(store.ownedProductIDs.contains(BillingProductID.lifetime))
        #expect(store.tier == .lifetime)
    }

    @Test("After a reinstall, a fresh profile still reads lifetime, and Restore says it was restored")
    func restoreAfterReinstallFindsLifetime() async throws {
        try await requireLocalStoreKit()
        try await session.buyProduct(identifier: BillingProductID.lifetime)
        let store = try await store(trialStartedAt: expired)
        #expect(store.tier == .lifetime)
        #expect(await store.restore() == .restored)
        #expect(store.tier == .lifetime)
    }

    @Test("Restore with nothing bought says so and leaves the tier alone")
    func restoreWithNothingBoughtSaysSo() async throws {
        let store = try await store(trialStartedAt: now)
        #expect(store.tier == .trial)
        #expect(await store.restore() == .nothingToRestore)
        #expect(store.tier == .trial)
    }

    @Test("A refund returns lifetime to free through the update stream and leaves the data alone")
    func refundRevokesLifetimeAndKeepsData() async throws {
        let mocks = MockRepositories()
        let before = try await snapshot(mocks)
        #expect(!before.contacts.isEmpty)
        let store = try await store(trialStartedAt: expired, profile: mocks.profile)
        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(store.tier == .lifetime)

        try session.refundTransaction(identifier: transaction(BillingProductID.lifetime).identifier)
        #expect(await waitUntil { store.tier == .free })
        #expect(try await snapshot(mocks) == before)
    }

    @Test("An interrupted purchase stays locked until its issue is resolved")
    func interruptedPurchaseStaysLockedUntilResolved() async throws {
        session.interruptedPurchasesEnabled = true
        let store = try await store(trialStartedAt: expired)
        let outcome = await store.purchase(BillingProductID.lifetime)
        #expect(outcome != .purchased)
        #expect(store.tier == .free)

        session.interruptedPurchasesEnabled = false
        try session.resolveIssueForTransaction(identifier: transaction(BillingProductID.lifetime).identifier)
        #expect(await waitUntil { store.tier == .lifetime })
    }

    @Test("Ask to Buy is pending, then approval unlocks through the update stream")
    func askToBuyPendingThenApproved() async throws {
        session.askToBuyEnabled = true
        let store = try await store(trialStartedAt: expired)
        #expect(await store.purchase(BillingProductID.lifetime) == .pending)
        #expect(store.tier == .free)

        try session.approveAskToBuyTransaction(identifier: transaction(BillingProductID.lifetime).identifier)
        #expect(await waitUntil { store.tier == .lifetime })
    }

    @Test("A failed purchase reports failed and leaves the tier alone")
    func failedPurchaseLeavesTierAlone() async throws {
        try await requireLocalStoreKit()
        try await session.setSimulatedError(.generic(.unknown), forAPI: .purchase)
        let store = try await store(trialStartedAt: now)
        #expect(await store.purchase(BillingProductID.lifetime) == .failed)
        #expect(store.tier == .trial)
        try await session.setSimulatedError(nil, forAPI: .purchase)
    }

    @Test("A tip is owned and unlocks nothing")
    func tipPurchaseDoesNotUnlock() async throws {
        let store = try await store(trialStartedAt: expired)
        #expect(await store.purchase(BillingProductID.tipCoffee) == .purchased)
        #expect(store.ownedProductIDs.contains(BillingProductID.tipCoffee))
        #expect(store.tier == .free)
    }

    private struct DataSnapshot: Equatable {
        let contacts: [UUID]
        let reminders: [UUID]
        let interactions: [UUID]
    }

    private func snapshot(_ mocks: MockRepositories) async throws -> DataSnapshot {
        let contacts = try await mocks.contacts.fetchAll().map(\.id).sorted { $0.uuidString < $1.uuidString }
        var interactions: [UUID] = []
        for id in contacts {
            interactions += try await mocks.interactions.fetchRecent(forContact: id, limit: 1_000).map(\.id)
        }
        let reminders = try await mocks.reminders.fetchAllPending().map(\.id)
        return DataSnapshot(
            contacts: contacts,
            reminders: reminders.sorted { $0.uuidString < $1.uuidString },
            interactions: interactions.sorted { $0.uuidString < $1.uuidString }
        )
    }
}
