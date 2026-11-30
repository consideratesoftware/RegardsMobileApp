import Foundation

/// Picks the `Billing` for this launch. Release always gets `StoreKitBilling`.
/// DEBUG rules, in order:
/// 1. `FONDEST_UI_TEST_ENTITLEMENT` set: `DebugBilling`. It is supported only
///    with `--fondest-mock-runtime`, so its clock is the mock runtime's frozen
///    clock, the same one the store reads.
/// 2. Any fixture launch argument without it: nil, so every existing UI test
///    runs on today's UI.
/// 3. A unit-test host (`XCTestConfigurationFilePath`): nil, so the host app
///    never finishes transactions behind a test's `SKTestSession`. It ranks
///    above rule 4 because the test action inherits the run action's
///    environment.
/// 4. `FONDEST_BILLING` equal to `storekit` (set by the Fondest scheme's run
///    action): `StoreKitBilling`.
/// 5. Anything else: nil. A Debug build launched without the scheme (on a
///    device, say) has no products and no local `.storekit`, and a developer
///    phone's trial start is months old, so it would open locked for good.
enum BillingConfiguration {
    static let fixtureArguments = [
        "--fondest-mock-runtime",
        "--fondest-first-launch-runtime",
        "--fondest-launch-fails-once",
        "--fondest-ready-without-runtime",
    ]

    @MainActor
    static func forCurrentProcess() -> (any Billing)? {
        make(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    }

    @MainActor
    static func make(arguments: [String], environment: [String: String]) -> (any Billing)? {
#if DEBUG
        if let entitlement = environment["FONDEST_UI_TEST_ENTITLEMENT"] {
            let isMockRuntime = arguments.contains("--fondest-mock-runtime")
            let clock: @Sendable () -> Date = { isMockRuntime ? MockRepositories.defaultNow : Date() }
            return DebugBilling(
                entitlement: DebugBilling.Scenario(rawValue: entitlement) ?? .trial,
                purchaseOutcome: DebugBilling.PurchaseResult(
                    rawValue: environment["FONDEST_UI_TEST_PURCHASE_OUTCOME"] ?? ""
                ) ?? .purchased,
                productsFail: environment["FONDEST_UI_TEST_PRODUCTS"] == "fail",
                clock: clock
            )
        }
        if arguments.contains(where: fixtureArguments.contains) { return nil }
        if environment["XCTestConfigurationFilePath"] != nil { return nil }
        return environment["FONDEST_BILLING"] == "storekit" ? StoreKitBilling() : nil
#else
        return StoreKitBilling()
#endif
    }
}

#if DEBUG
/// The DEBUG UI-test and unit-test `Billing`. It never touches StoreKit.
/// `entitlement` sets the starting state: `trial` (first download 4 days
/// before `clock()`), `ended` (8 days before) or `lifetime` (owns the unlock).
/// Tests change `owned` and call `send()` to fake a transaction update.
///
/// Main-actor isolated, as `Billing` is, so its mutable state needs no lock.
@MainActor
final class DebugBilling: Billing {
    enum Scenario: String {
        case trial
        case ended
        case lifetime
    }

    enum PurchaseResult: String {
        case purchased
        case pending
        case failed
        case cancelled
    }

    struct ProductsUnavailable: Error {}

    static let catalog = [
        BillingProduct(id: BillingProductID.lifetime, displayName: "Lifetime access", displayPrice: "$4.99"),
        BillingProduct(id: BillingProductID.tipCoffee, displayName: "Coffee", displayPrice: "$2.99"),
        BillingProduct(id: BillingProductID.tipThanks, displayName: "Thanks", displayPrice: "$6.99"),
        BillingProduct(id: BillingProductID.tipFeature, displayName: "Fund the next feature", displayPrice: "$14.99"),
    ]

    var owned: Set<String>
    var purchaseOutcome: PurchaseResult
    var productsFail: Bool
    /// Nil derives the outcome from `owned`.
    var restoreOutcome: RestoreOutcome?
    private(set) var purchaseCount = 0
    private let firstDownload: Date
    private let updates: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init(
        entitlement: Scenario,
        purchaseOutcome: PurchaseResult = .purchased,
        productsFail: Bool = false,
        clock: @escaping @Sendable () -> Date
    ) {
        let day: TimeInterval = 86_400
        owned = entitlement == .lifetime ? [BillingProductID.lifetime] : []
        firstDownload = clock().addingTimeInterval(entitlement == .trial ? -4 * day : -8 * day)
        self.purchaseOutcome = purchaseOutcome
        self.productsFail = productsFail
        (updates, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .unbounded)
    }

    func products(_ ids: [String]) async throws -> [BillingProduct] {
        if productsFail { throw ProductsUnavailable() }
        return Self.catalog.filter { ids.contains($0.id) }
    }

    func purchase(_ id: String) async -> PurchaseOutcome {
        purchaseCount += 1
        switch purchaseOutcome {
        case .purchased:
            owned.insert(id)
            return .purchased
        case .pending: return .pending
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    func ownedProductIDs() async -> Set<String> { owned }

    func firstDownloadDate() async -> Date? { firstDownload }

    func restore() async -> RestoreOutcome {
        if let restoreOutcome { return restoreOutcome }
        return owned.contains(BillingProductID.lifetime) ? .restored : .nothingToRestore
    }

    /// One stream for the one store that listens.
    func transactionUpdates() -> AsyncStream<Void> { updates }

    func send() {
        continuation.yield()
    }
}
#endif
