import Foundation
import Testing
@testable import Regards

/// Locates this test bundle, which holds `Products.storekit`.
final class BillingTestBundle {
    static var bundle: Bundle { Bundle(for: BillingTestBundle.self) }

    static func productsConfigurationURL() throws -> URL {
        try #require(bundle.url(forResource: "Products", withExtension: "storekit"))
    }
}

/// The StoreKit test configuration and `BillingProductID` must name the same
/// products, or the paywall would ask the App Store for ids it doesn't sell.
struct StoreKitConfigurationTests {
    private struct ConfiguredProduct: Decodable {
        let productID: String
        let type: String
        let displayPrice: String
        let familyShareable: Bool
    }

    private struct Configuration: Decodable {
        let products: [ConfiguredProduct]
    }

    @Test("Products.storekit matches the product id constants and §4 prices, with no app name")
    func storeKitFileMatchesProductIDConstants() throws {
        let data = try Data(contentsOf: BillingTestBundle.productsConfigurationURL())
        let products = try JSONDecoder().decode(Configuration.self, from: data).products
        #expect(products.map(\.productID).sorted() == BillingProductID.all.sorted())
        #expect(products.allSatisfy { $0.type == "NonConsumable" && !$0.familyShareable })
        let prices = Dictionary(uniqueKeysWithValues: products.map { ($0.productID, $0.displayPrice) })
        #expect(prices == [
            BillingProductID.lifetime: "4.99",
            BillingProductID.tipCoffee: "2.99",
            BillingProductID.tipThanks: "6.99",
            BillingProductID.tipFeature: "14.99",
        ])
        #expect(BillingProductID.all.allSatisfy { !$0.lowercased().contains("regards") })
        #expect(Set(BillingProductID.all).count == 4)
    }
}
