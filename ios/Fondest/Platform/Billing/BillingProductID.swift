import Foundation

/// The App Store product ids (ARCHITECTURE.md §20 item 14). This file and
/// `FondestTests/StoreKit/Products.storekit` are the only places they are
/// written, and `StoreKitConfigurationTests` fails if the two drift. They
/// carry no app name, because the app is being renamed.
enum BillingProductID {
    /// The one non-consumable that unlocks the app for good (§4).
    static let lifetime = "unlock.lifetime"
    /// Non-consumable tips (§4 "post-purchase only"). They unlock nothing.
    static let tipCoffee = "tip.coffee"
    static let tipThanks = "tip.thanks"
    static let tipFeature = "tip.feature"

    static let tips = [tipCoffee, tipThanks, tipFeature]
    static let all = [lifetime] + tips
}
