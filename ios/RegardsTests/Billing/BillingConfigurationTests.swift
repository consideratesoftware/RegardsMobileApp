import Foundation
import Testing
@testable import Regards

/// The DEBUG launch rules in `BillingConfiguration`.
@MainActor
struct BillingConfigurationTests {
    @Test("A mock-runtime UI test gets DebugBilling on the frozen mock clock")
    func uiTestEntitlementGetsDebugBillingOnTheMockClock() async throws {
        let billing = BillingConfiguration.make(
            arguments: ["--regards-mock-runtime"],
            environment: ["REGARDS_UI_TEST_ENTITLEMENT": "trial", "REGARDS_UI_TEST_PURCHASE_OUTCOME": "pending"]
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

    @Test("A plain DEBUG launch gets StoreKit")
    func plainLaunchGetsStoreKit() {
        #expect(BillingConfiguration.make(arguments: [], environment: [:]) is StoreKitBilling)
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
