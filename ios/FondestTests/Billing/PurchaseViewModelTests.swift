import Foundation
import Testing
@testable import Fondest

/// `PurchaseViewModel` over `DebugBilling`: load, buy and restore messages,
/// the busy guard, and the tip row state.
@MainActor
struct PurchaseViewModelTests {
    let now = MockRepositories.defaultNow

    private func debugBilling(_ scenario: DebugBilling.Scenario) -> DebugBilling {
        let now = now
        return DebugBilling(entitlement: scenario, clock: { now })
    }

    private func store(_ billing: any Billing) -> EntitlementStore {
        let now = now
        return EntitlementStore(
            billing: billing,
            profile: ScriptedProfileRepository(trialStartedAt: nil),
            clock: { now }
        )
    }

    /// A view model whose announcements land in `announced`.
    private func viewModel(
        _ store: EntitlementStore,
        productIDs: [String] = [BillingProductID.lifetime],
        announced: AnnouncementLog
    ) -> PurchaseViewModel {
        PurchaseViewModel(store: store, productIDs: productIDs, announce: { announced.messages.append($0) })
    }

    @Test("A failed product load offers a retry that then loads the price")
    func loadFailureOffersRetry() async {
        let billing = debugBilling(.trial)
        billing.productsFail = true
        let viewModel = viewModel(store(billing), announced: AnnouncementLog())
        await viewModel.load()
        #expect(viewModel.loadState == .failed)

        billing.productsFail = false
        await viewModel.load()
        #expect(viewModel.loadState == .loaded([DebugBilling.catalog[0]]))
    }

    @Test("A pending purchase says it waits for approval and does not unlock")
    func pendingPurchaseSaysWaitingForApproval() async {
        let billing = debugBilling(.trial)
        billing.purchaseOutcome = .pending
        let store = store(billing)
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, announced: announced)
        let outcome = await viewModel.buy(BillingProductID.lifetime)
        #expect(outcome == .pending)
        #expect(viewModel.message == PurchaseViewModel.pendingText)
        #expect(announced.messages == [PurchaseViewModel.pendingText])
        #expect(store.tier == .trial)
        // DebugBilling's trial started 4 days before the store's clock.
        #expect(store.trialDaysLeft == 3)
    }

    @Test("A failed purchase says try again")
    func failedPurchaseSaysTryAgain() async {
        let billing = debugBilling(.ended)
        billing.purchaseOutcome = .failed
        let store = store(billing)
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, announced: announced)
        await viewModel.buy(BillingProductID.lifetime)
        #expect(viewModel.message == PurchaseViewModel.failedText)
        #expect(announced.messages == [PurchaseViewModel.failedText])
        #expect(store.tier == .free)
        #expect(!viewModel.isBusy)
    }

    @Test("A cancelled purchase shows and announces nothing")
    func cancelledPurchaseShowsNothing() async {
        let billing = debugBilling(.trial)
        billing.purchaseOutcome = .cancelled
        let announced = AnnouncementLog()
        let viewModel = viewModel(store(billing), announced: announced)
        let outcome = await viewModel.buy(BillingProductID.lifetime)
        #expect(outcome == .cancelled)
        #expect(viewModel.message == nil)
        #expect(announced.messages.isEmpty)
    }

    // Mutation: remove the `guard !isBusy` in `buy` and the second tap makes
    // a second purchase call.
    @Test("A second buy while one runs is ignored")
    func secondBuyWhileBusyIsIgnored() async {
        let debug = debugBilling(.trial)
        let billing = GatedPurchaseBilling(wrapped: debug)
        let store = store(billing)
        let viewModel = viewModel(store, announced: AnnouncementLog())
        let first = Task { await viewModel.buy(BillingProductID.lifetime) }
        await billing.gate.waitUntilArrived()
        #expect(viewModel.isBusy)

        let second = await viewModel.buy(BillingProductID.lifetime)
        #expect(second == nil)

        await billing.gate.open()
        #expect(await first.value == .purchased)
        #expect(debug.purchaseCount == 1)
        #expect(store.tier == .lifetime)
        #expect(viewModel.message == PurchaseViewModel.unlockedText)
        #expect(!viewModel.isBusy)
    }

    @Test("Restore with nothing bought says no purchase was found")
    func restoreNothingFoundMessage() async {
        let announced = AnnouncementLog()
        let viewModel = viewModel(store(debugBilling(.trial)), announced: announced)
        await viewModel.restore()
        #expect(viewModel.message == PurchaseViewModel.nothingToRestoreText)
        #expect(announced.messages == [PurchaseViewModel.nothingToRestoreText])
    }

    @Test("A failed restore says try again, and a later good restore replaces the line")
    func restoreFailedMessage() async {
        let billing = debugBilling(.lifetime)
        billing.restoreOutcome = .failed
        let announced = AnnouncementLog()
        let viewModel = viewModel(store(billing), announced: announced)
        await viewModel.restore()
        #expect(viewModel.message == PurchaseViewModel.restoreFailedText)

        billing.restoreOutcome = nil
        await viewModel.restore()
        #expect(viewModel.message == PurchaseViewModel.restoredText)
        #expect(announced.messages == [PurchaseViewModel.restoreFailedText, PurchaseViewModel.restoredText])
    }

    @Test("A bought tip shows as owned, and the other tips stay buyable")
    func boughtTipIsThanksNotAButton() async {
        let billing = debugBilling(.lifetime)
        let store = store(billing)
        await store.refresh()
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, productIDs: BillingProductID.tips, announced: announced)
        await viewModel.load()
        #expect(viewModel.loadState == .loaded(Array(DebugBilling.catalog.dropFirst())))
        #expect(viewModel.rowState(for: BillingProductID.tipCoffee) == .available)

        await viewModel.buy(BillingProductID.tipCoffee)
        #expect(viewModel.rowState(for: BillingProductID.tipCoffee) == .owned)
        #expect(viewModel.rowState(for: BillingProductID.tipThanks) == .available)
        #expect(viewModel.rowState(for: BillingProductID.tipFeature) == .available)
        #expect(announced.messages == [PurchaseViewModel.tipThanksText])
        #expect(store.tier == .lifetime)
    }

    @Test("A purchased lifetime unlock announces the thank-you line")
    func purchasedLifetimeAnnouncesUnlocked() async {
        let store = store(debugBilling(.ended))
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, announced: announced)
        #expect(await viewModel.buy(BillingProductID.lifetime) == .purchased)
        #expect(viewModel.message == PurchaseViewModel.unlockedText)
        #expect(announced.messages == [PurchaseViewModel.unlockedText])
        #expect(store.tier == .lifetime)
    }

    // The paywall's tier change arrives after buy() and restore() return, so
    // isBusy is already false. Mutation: drop the announcedUnlock check and
    // each case announces the unlock a second time.
    @Test("The paywall's unlock announcement never repeats this sheet's own buy or restore")
    func unlockAnnouncementDoesNotRepeatOwnResult() async {
        let bought = store(debugBilling(.ended))
        let boughtLog = AnnouncementLog()
        let buying = viewModel(bought, announced: boughtLog)
        await buying.buy(BillingProductID.lifetime)
        buying.announceUnlockIfNeeded()
        #expect(boughtLog.messages == [PurchaseViewModel.unlockedText])

        let restoredBilling = debugBilling(.ended)
        restoredBilling.owned = [BillingProductID.lifetime]
        let restoreLog = AnnouncementLog()
        let restoring = viewModel(store(restoredBilling), announced: restoreLog)
        await restoring.restore()
        restoring.announceUnlockIfNeeded()
        #expect(restoreLog.messages == [PurchaseViewModel.restoredText])

        // An approval that arrives on its own is announced once.
        let approvalLog = AnnouncementLog()
        let waiting = viewModel(store(debugBilling(.ended)), announced: approvalLog)
        waiting.announceUnlockIfNeeded()
        waiting.announceUnlockIfNeeded()
        #expect(approvalLog.messages == [PurchaseViewModel.unlockedText])
    }

    @Test("A failed tip says try again, leaves every tip buyable, and keeps lifetime")
    func failedTipSaysTryAgain() async {
        let billing = debugBilling(.lifetime)
        billing.purchaseOutcome = .failed
        let store = store(billing)
        await store.refresh()
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, productIDs: BillingProductID.tips, announced: announced)
        await viewModel.buy(BillingProductID.tipThanks)
        #expect(viewModel.message == PurchaseViewModel.failedText)
        #expect(announced.messages == [PurchaseViewModel.failedText])
        for id in BillingProductID.tips {
            #expect(viewModel.rowState(for: id) == .available)
        }
        #expect(store.tier == .lifetime)
    }

    @Test("A restore in lifetime finds the unlock and keeps the tier")
    func restoreInLifetimeSaysRestored() async {
        let store = store(debugBilling(.lifetime))
        await store.refresh()
        let announced = AnnouncementLog()
        let viewModel = viewModel(store, productIDs: [], announced: announced)
        await viewModel.restore()
        #expect(viewModel.message == PurchaseViewModel.restoredText)
        #expect(announced.messages == [PurchaseViewModel.restoredText])
        #expect(store.tier == .lifetime)
    }

    @Test("The status line counts the days left and names each tier")
    func statusLineNamesEachTier() {
        #expect(PurchaseViewModel.statusLine(tier: .trial, daysLeft: 3) == "Free trial: 3 days left")
        #expect(PurchaseViewModel.statusLine(tier: .trial, daysLeft: 1) == "Free trial: 1 day left")
        #expect(PurchaseViewModel.statusLine(tier: .trial, daysLeft: nil) == "Free trial")
        #expect(PurchaseViewModel.statusLine(tier: .free, daysLeft: 0) == "Free trial ended")
        #expect(PurchaseViewModel.statusLine(tier: .lifetime, daysLeft: nil) == "Lifetime access unlocked")
        #expect(PurchaseViewModel.statusLine(tier: nil, daysLeft: nil) == nil)
    }
}

/// Collects announcements. Main-actor isolated, as the announcer is.
@MainActor
private final class AnnouncementLog {
    var messages: [String] = []
}

/// Wraps `DebugBilling` and parks every purchase on `gate`, so a test can
/// act while a purchase is in flight.
@MainActor
private final class GatedPurchaseBilling: Billing {
    let wrapped: DebugBilling
    let gate = AsyncGate()

    init(wrapped: DebugBilling) {
        self.wrapped = wrapped
    }

    func products(_ ids: [String]) async throws -> [BillingProduct] { try await wrapped.products(ids) }
    func purchase(_ id: String) async -> PurchaseOutcome {
        await gate.wait()
        return await wrapped.purchase(id)
    }
    func ownedProductIDs() async -> Set<String> { await wrapped.ownedProductIDs() }
    func firstDownloadDate() async -> Date? { await wrapped.firstDownloadDate() }
    func restore() async -> RestoreOutcome { await wrapped.restore() }
    func transactionUpdates() -> AsyncStream<Void> { wrapped.transactionUpdates() }
}
