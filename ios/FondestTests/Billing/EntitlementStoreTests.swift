import Foundation
import Testing
@testable import Fondest

/// `EntitlementStore`'s invariants over `DebugBilling` and a gated fake.
@MainActor
struct EntitlementStoreTests {
    let now = MockRepositories.defaultNow

    private func store(
        _ billing: any Billing,
        profile: ScriptedProfileRepository = ScriptedProfileRepository(trialStartedAt: nil)
    ) -> EntitlementStore {
        let now = now
        return EntitlementStore(billing: billing, profile: profile, clock: { now })
    }

    private func debugBilling(_ scenario: DebugBilling.Scenario) -> DebugBilling {
        let now = now
        return DebugBilling(entitlement: scenario, clock: { now })
    }

    @Test("An unread store has no tier and never locks; a read ended trial does")
    func unreadStoreNeverLocks() async {
        let store = store(debugBilling(.ended))
        #expect(store.tier == nil)
        #expect(store.trialEndsAt == nil)
        #expect(!store.isLocked)
        await store.refresh()
        #expect(store.tier == .free)
        #expect(store.isLocked)
        #expect(store.trialEndsAt == now - 8 * 86_400 + Entitlement.trialLength)
    }

    // The profile start (9 days ago) ended the trial; the download date alone
    // (4 days ago) would not. Mutation: applying the result when the profile
    // read throws (with a nil start) makes the tier trial here, and nil the
    // first time.
    @Test("A failed profile read keeps the last tier, and a first failed read leaves the store unlocked")
    func failedProfileReadKeepsLastTier() async {
        let billing = debugBilling(.trial)
        let profile = ScriptedProfileRepository(trialStartedAt: now - 9 * 86_400)
        let store = store(billing, profile: profile)
        await store.refresh()
        #expect(store.tier == .free)

        await profile.setFails(true)
        billing.owned.insert(BillingProductID.tipCoffee)
        await store.refresh()
        #expect(store.tier == .free)
        #expect(store.ownedProductIDs.isEmpty)

        let failingProfile = ScriptedProfileRepository(trialStartedAt: nil)
        await failingProfile.setFails(true)
        let unread = self.store(debugBilling(.ended), profile: failingProfile)
        await unread.refresh()
        #expect(unread.tier == nil)
        #expect(!unread.isLocked)
    }

    // A failed profile read used to drop the whole refresh, so a paying user
    // stayed locked until the next foreground.
    @Test("A lifetime purchase unlocks even when the profile read fails")
    func lifetimeAppliesWhenProfileReadFails() async {
        let billing = debugBilling(.ended)
        let profile = ScriptedProfileRepository(trialStartedAt: nil)
        let store = store(billing, profile: profile)
        await store.refresh()
        #expect(store.isLocked)

        await profile.setFails(true)
        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(store.tier == .lifetime)
        #expect(!store.isLocked)
        #expect(store.ownedProductIDs == [BillingProductID.lifetime])
    }

    // Mutation: remove the `current == generation` guard and the stale read
    // writes `free` over the newer `lifetime`.
    @Test("A refresh that started earlier can't overwrite a newer one")
    func staleRefreshDoesNotOverwriteANewerOne() async {
        let debug = debugBilling(.ended)
        let billing = GatedFirstReadBilling(wrapped: debug)
        let store = store(billing)
        let stale = Task { await store.refresh() }
        await billing.gate.waitUntilArrived()

        debug.owned.insert(BillingProductID.lifetime)
        await store.refresh()
        #expect(store.tier == .lifetime)

        await billing.gate.open()
        _ = await stale.value
        #expect(store.tier == .lifetime)
    }

    @Test("A transaction update refreshes the tier without a manual refresh")
    func transactionUpdateRefreshes() async {
        let billing = debugBilling(.ended)
        let store = store(billing)
        await store.start()
        #expect(store.tier == .free)

        billing.owned.insert(BillingProductID.lifetime)
        billing.send()
        #expect(await pollUntil { store.tier == .lifetime })
    }

    // StoreKit delivers updates over XPC, off the main actor's queue. Mutation:
    // calling `waitUntil` here runs the 10,000-yield helper, which ends long
    // before the 500 ms delay, so this fails.
    @Test("pollUntil waits on the clock for a condition that turns true later")
    func pollUntilWaitsOnTheClock() async {
        let flag = DelayedFlag()
        Task {
            try? await Task.sleep(for: .milliseconds(500)) // A cancelled sleep only sets the flag early.
            flag.isSet = true
        }
        #expect(await pollUntil { flag.isSet })
    }

    @Test("A tip is owned but unlocks nothing")
    func tipDoesNotChangeTier() async {
        let billing = debugBilling(.ended)
        billing.owned = [BillingProductID.tipCoffee]
        let store = store(billing)
        await store.refresh()
        #expect(store.tier == .free)
        #expect(store.ownedProductIDs == [BillingProductID.tipCoffee])
    }

    @Test("Purchase and restore each refresh the tier")
    func purchaseAndRestoreRefresh() async {
        let store = store(debugBilling(.ended))
        await store.refresh()
        #expect(store.tier == .free)
        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(store.tier == .lifetime)

        let reinstalled = debugBilling(.ended)
        reinstalled.owned = [BillingProductID.lifetime]
        let restoring = self.store(reinstalled)
        #expect(restoring.tier == nil)
        #expect(await restoring.restore() == .restored)
        #expect(restoring.tier == .lifetime)
    }

    // A refund reaches the store only through the update stream. Mutation:
    // skip the refresh in the listener and the tier stays lifetime.
    @Test("A refund through the update stream returns lifetime to trial or free")
    func refundReturnsLifetimeToTrialOrFree() async {
        for (scenario, expected) in [(DebugBilling.Scenario.trial, EntitlementTier.trial), (.ended, .free)] {
            let billing = debugBilling(scenario)
            billing.owned = [BillingProductID.lifetime, BillingProductID.tipCoffee]
            let store = store(billing)
            await store.start()
            #expect(store.tier == .lifetime)

            billing.owned = [BillingProductID.tipCoffee]
            billing.send()
            #expect(await pollUntil { store.tier == expected })
            #expect(store.ownedProductIDs == [BillingProductID.tipCoffee])
        }
    }

    @Test("A reinstall can't restart the trial: an older first-download date beats a fresh profile start")
    func olderFirstDownloadBeatsFreshProfileStart() async {
        let profile = ScriptedProfileRepository(trialStartedAt: now)
        let store = store(debugBilling(.ended), profile: profile)
        await store.refresh()
        #expect(store.tier == .free)
        #expect(store.trialEndsAt == now - 8 * 86_400 + Entitlement.trialLength)

        // The other direction: a profile start older than the download date wins.
        let olderProfile = ScriptedProfileRepository(trialStartedAt: now - 9 * 86_400)
        let older = self.store(debugBilling(.trial), profile: olderProfile)
        await older.refresh()
        #expect(older.tier == .free)
    }

    @Test("A refresh and a purchase never write the profile")
    func billingNeverWritesTheProfile() async throws {
        let started = now - 2 * 86_400
        let profile = ScriptedProfileRepository(trialStartedAt: started)
        let before = try await profile.fetch()
        let store = store(debugBilling(.ended), profile: profile)
        await store.refresh()
        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(store.tier == .lifetime)
        #expect(try await profile.fetch() == before)
    }

    // Before this, only a foreground, a transaction update, a purchase or a
    // restore refreshed, so the trial never ended while the app stayed open.
    @Test("A trial that ends while the app stays open locks at the deadline, and the day count drops on time")
    func trialDeadlinesRefreshWithoutAForeground() async {
        let clock = MutableClock(now)
        // The trial ends 2 days and 60 s from now: 3 days left.
        let profile = ScriptedProfileRepository(trialStartedAt: now - Entitlement.trialLength + 2 * 86_400 + 60)
        let waits = WaitLog()
        let store = EntitlementStore(
            billing: debugBilling(.trial),
            profile: profile,
            clock: { clock.now() },
            sleep: { duration in
                await waits.append(duration)
                clock.advance(by: Double(duration.components.seconds))
            }
        )
        await store.refresh()
        #expect(store.trialDaysLeft == 3)

        await store.refreshAtTrialDeadlines()
        #expect(await waits.durations == [.seconds(60), .seconds(86_400), .seconds(86_400)])
        #expect(store.tier == .free)
        #expect(store.isLocked)
        #expect(store.trialDaysLeft == 0)
    }

    @Test("The deadline refresh does nothing for a lifetime tier")
    func trialDeadlinesSkipLifetime() async {
        let waits = WaitLog()
        let now = now
        let store = EntitlementStore(
            billing: debugBilling(.lifetime),
            profile: ScriptedProfileRepository(trialStartedAt: nil),
            clock: { now },
            sleep: { await waits.append($0) }
        )
        await store.refresh()
        await store.refreshAtTrialDeadlines()
        #expect(await waits.durations.isEmpty)
        #expect(store.tier == .lifetime)
    }

    // MARK: The write gate (TF-14 part 2)

    @Test("allowsChange while locked refuses the change and presents the paywall")
    func allowsChangeWhileLockedAsksForPaywall() async {
        let store = store(debugBilling(.ended))
        await store.refresh()
        #expect(!store.allowsChange())
        #expect(store.isPaywallPresented)
    }

    @Test("allowsChange in a trial or with the unlock allows the change and asks nothing")
    func allowsChangeInTrialAndLifetimeAsksNothing() async {
        for scenario in [DebugBilling.Scenario.trial, .lifetime] {
            let store = store(debugBilling(scenario))
            await store.refresh()
            #expect(store.allowsChange())
            #expect(!store.isPaywallPresented)
        }
    }

    // Mutation: `isLocked` treating a nil tier as locked fails this.
    @Test("An unread store allows the change: an unknown tier never locks")
    func unreadStoreAllowsChange() {
        let store = store(debugBilling(.ended))
        #expect(store.allowsChange())
        #expect(!store.isPaywallPresented)
    }

    // The app was suspended when the trial ended, so the applied tier is
    // still trial and no refresh has applied. Every in-app gate reads only
    // `isLocked`. Fails when `isLocked` is `tier == .free` alone.
    @Test("A trial whose end has passed locks before any refresh applies")
    func endedTrialLocksBeforeRefresh() async throws {
        let clock = MutableClock(now)
        let store = EntitlementStore(
            billing: debugBilling(.trial),
            profile: ScriptedProfileRepository(trialStartedAt: nil),
            clock: { clock.now() }
        )
        await store.refresh()
        #expect(store.tier == .trial)
        #expect(store.allowsChange())
        let end = try #require(store.trialEndsAt)
        clock.advance(by: end.timeIntervalSince(clock.now()) + 60)

        #expect(store.tier == .trial)
        #expect(store.isLocked)
        #expect(!store.allowsChange())
        #expect(store.isPaywallPresented)
    }

    @Test("lockedLabel appends the unlock note to a control's label")
    func lockedLabelAppendsUnlockToChange() {
        #expect(EntitlementStore.lockedLabel("Save") == "Save. Unlock to change.")
        #expect(EntitlementStore.lockedHint == "Opens the unlock screen.")
    }

    @Test("A refresh a newer one stops from applying still returns the tier it read")
    func staleRefreshReturnsItsTier() async {
        let debug = debugBilling(.ended)
        let billing = GatedFirstReadBilling(wrapped: debug)
        let profile = ScriptedProfileRepository(trialStartedAt: nil)
        let store = store(billing, profile: profile)
        let stale = Task { await store.refresh() }
        await billing.gate.waitUntilArrived()
        await profile.setFails(true)
        #expect(await store.refresh() == nil)
        await profile.setFails(false)

        await billing.gate.open()
        #expect(await stale.value == .free)
        #expect(store.tier == nil)
    }

    @Test("requestPaywall presents the paywall")
    func requestPaywallPresents() {
        let store = store(debugBilling(.ended))
        #expect(!store.isPaywallPresented)
        store.requestPaywall()
        #expect(store.isPaywallPresented)
    }
}

/// Records each wait the deadline refresh asks for.
private actor WaitLog {
    private(set) var durations: [Duration] = []

    func append(_ duration: Duration) { durations.append(duration) }
}

@MainActor
private final class DelayedFlag {
    var isSet = false
}
