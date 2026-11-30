import Foundation
import Testing
@testable import Regards

/// The DEBUG launch rules in `BillingConfiguration`.
@MainActor
struct BillingConfigurationTests {
    @Test("A mock-runtime UI test gets DebugBilling on the frozen mock clock, even with the StoreKit opt-in")
    func uiTestEntitlementGetsDebugBillingOnTheMockClock() async throws {
        let billing = BillingConfiguration.make(
            arguments: ["--regards-mock-runtime"],
            environment: [
                "REGARDS_UI_TEST_ENTITLEMENT": "trial",
                "REGARDS_UI_TEST_PURCHASE_OUTCOME": "pending",
                "REGARDS_BILLING": "storekit",
            ]
        )
        let debug = try #require(billing as? DebugBilling)
        #expect(await debug.firstDownloadDate() == MockRepositories.defaultNow - 4 * 86_400)
        #expect(await debug.purchase(BillingProductID.lifetime) == .pending)
        #expect(await debug.ownedProductIDs().isEmpty)
    }

    @Test("A fixture launch without an entitlement, or a unit-test host, gets no billing")
    func fixturesAndTestHostGetNoBilling() {
        for argument in BillingConfiguration.fixtureArguments {
            #expect(BillingConfiguration.make(arguments: [argument], environment: [:]) == nil)
        }
        #expect(BillingConfiguration.make(arguments: [], environment: ["XCTestConfigurationFilePath": "x"]) == nil)
    }

    @Test("A plain DEBUG launch, as on a device without the scheme, gets no billing")
    func plainDebugLaunchGetsNoBilling() {
        #expect(BillingConfiguration.make(arguments: [], environment: [:]) == nil)
    }

    @Test("A run from the Regards scheme opts in to StoreKit")
    func storeKitOptInGetsStoreKit() {
        let billing = BillingConfiguration.make(arguments: [], environment: ["REGARDS_BILLING": "storekit"])
        #expect(billing is StoreKitBilling)
    }

    @Test("Only the exact value storekit opts in", arguments: ["", "1", "StoreKit", "debug"])
    func otherOptInValuesGetNoBilling(value: String) {
        #expect(BillingConfiguration.make(arguments: [], environment: ["REGARDS_BILLING": value]) == nil)
    }

    @Test("The unit-test host and fixture launches ignore the inherited StoreKit opt-in")
    func testHostAndFixturesIgnoreTheOptIn() {
        let optIn = ["REGARDS_BILLING": "storekit"]
        var host = optIn
        host["XCTestConfigurationFilePath"] = "x"
        #expect(BillingConfiguration.make(arguments: [], environment: host) == nil)
        for argument in BillingConfiguration.fixtureArguments {
            #expect(BillingConfiguration.make(arguments: [argument], environment: optIn) == nil)
        }
    }

    @Test("DebugBilling's lifetime scenario owns the unlock and its products can fail to load")
    func debugBillingScenarios() async throws {
        let now = MockRepositories.defaultNow
        let lifetime = DebugBilling(entitlement: .lifetime, clock: { now })
        #expect(await lifetime.ownedProductIDs() == [BillingProductID.lifetime])
        #expect(await lifetime.restore() == .restored)
        #expect(try await lifetime.products(BillingProductID.all).map(\.id) == BillingProductID.all)

        let failing = DebugBilling(entitlement: .ended, productsFail: true, clock: { now })
        await #expect(throws: DebugBilling.ProductsUnavailable.self) {
            try await failing.products(BillingProductID.all)
        }
        #expect(await failing.restore() == .nothingToRestore)
    }
}
