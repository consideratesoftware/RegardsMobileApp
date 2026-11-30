import Foundation

/// A product as the paywall and Settings show it. Plain values, so no screen
/// imports StoreKit.
struct BillingProduct: Sendable, Equatable, Identifiable {
    let id: String
    let displayName: String
    /// The localized price string the App Store gives, such as "$4.99".
    let displayPrice: String
}

enum PurchaseOutcome: Sendable, Equatable {
    case purchased
    /// Ask to Buy or an interrupted purchase. The transaction arrives later
    /// through `transactionUpdates()` if it goes through.
    case pending
    /// The user closed the sheet. Nothing to say.
    case cancelled
    case failed
}

enum RestoreOutcome: Sendable, Equatable {
    case restored
    case nothingToRestore
    /// The user cancelled the App Store sign-in.
    case cancelled
    case failed
}

/// The App Store seam. It has 3 users: `StoreKitBilling` in production, the
/// DEBUG UI-test fake `DebugBilling`, and unit-test fakes.
///
/// Main-actor isolated: `Product.purchase(options:)` is main-actor anyway, the
/// only caller (`EntitlementStore`) is main-actor, and isolation keeps the
/// fakes' mutable state safe without Sendable work on either CI compiler.
@MainActor
protocol Billing: AnyObject {
    /// Throws when the App Store can't load them, so the paywall can offer a
    /// retry. Unknown ids are left out.
    func products(_ ids: [String]) async throws -> [BillingProduct]
    func purchase(_ id: String) async -> PurchaseOutcome
    /// Ids of the verified, unrevoked purchases the account owns now.
    func ownedProductIDs() async -> Set<String>
    /// The App Store first-download date, or nil when unknown.
    func firstDownloadDate() async -> Date?
    func restore() async -> RestoreOutcome
    /// One element per transaction change: a purchase approved later, a
    /// refund, or a purchase made on another device. Called once per store.
    func transactionUpdates() -> AsyncStream<Void>
}
