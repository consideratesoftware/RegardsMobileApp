import Foundation
import Observation
import SwiftUI

/// Loads products, buys one, and restores, for the paywall (the lifetime
/// unlock) and for Settings (the tips and Restore). Both use the same state:
/// one action at a time, and every message is announced.
///
/// Main-actor isolated because SwiftUI observes it and `EntitlementStore` is
/// main-actor.
@Observable @MainActor
final class PurchaseViewModel {
    enum LoadState: Equatable {
        case loading
        case loaded([BillingProduct])
        case failed
    }

    /// How a product row shows: a button to buy it, or text once it is owned.
    enum RowState: Equatable {
        case available
        case owned
    }

    static let loadFailedText = "Couldn't load the price from the App Store."
    static let pendingText = "Your purchase is waiting for approval. It unlocks when it's approved."
    static let failedText = "The purchase didn't finish. Try again."
    static let unlockedText = "Lifetime access unlocked. Thank you."
    static let tipThanksText = "Thank you for the tip."
    static let restoredText = "Purchase restored."
    static let nothingToRestoreText = "No purchase found for this Apple Account."
    static let restoreFailedText = "Couldn't restore purchases. Try again."

    private(set) var loadState: LoadState = .loading
    /// The result of the last buy or restore. Cleared when the next one starts.
    private(set) var message: String?
    /// True while a buy or restore runs. A second one is ignored.
    private(set) var isBusy = false
    /// True once this view model has announced the lifetime unlock, from its
    /// own buy or restore or from `announceUnlockIfNeeded`.
    private(set) var announcedUnlock = false

    let store: EntitlementStore
    private let productIDs: [String]
    private let announce: @MainActor (String) -> Void

    init(
        store: EntitlementStore,
        productIDs: [String],
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) {
        self.store = store
        self.productIDs = productIDs
        self.announce = announce
    }

    /// Loads the products. Also the Try Again action.
    func load() async {
        loadState = .loading
        do {
            let products = try await store.products(productIDs)
            loadState = .loaded(productIDs.compactMap { id in products.first { $0.id == id } })
        } catch {
            loadState = .failed
        }
    }

    @discardableResult
    func buy(_ id: String) async -> PurchaseOutcome? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        message = nil
        let outcome = await store.purchase(id)
        switch outcome {
        case .purchased:
            if id == BillingProductID.lifetime { announcedUnlock = true }
            show(id == BillingProductID.lifetime ? Self.unlockedText : Self.tipThanksText)
        case .pending:
            show(Self.pendingText)
        case .failed:
            show(Self.failedText)
        case .cancelled:
            break
        }
        return outcome
    }

    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        switch await store.restore() {
        case .restored:
            announcedUnlock = true
            show(Self.restoredText)
        case .nothingToRestore:
            show(Self.nothingToRestoreText)
        case .failed:
            show(Self.restoreFailedText)
        case .cancelled:
            break
        }
    }

    /// The paywall calls this when the tier turns lifetime. It announces the
    /// unlock once, and stays quiet when this view model's own buy or restore
    /// already announced it. The tier change reaches the view after the buy
    /// or restore returns, so `isBusy` alone can't tell the two apart.
    func announceUnlockIfNeeded() {
        guard !isBusy, !announcedUnlock else { return }
        announcedUnlock = true
        announce(Self.unlockedText)
    }

    func rowState(for id: String) -> RowState {
        store.ownedProductIDs.contains(id) ? .owned : .available
    }

    /// The one-line status the paywall and Settings show. Nil while the tier
    /// is unread.
    nonisolated static func statusLine(tier: EntitlementTier?, daysLeft: Int?) -> String? {
        switch tier {
        case .lifetime:
            return "Lifetime access unlocked"
        case .free:
            return "Free trial ended"
        case .trial:
            guard let daysLeft else { return "Free trial" }
            return daysLeft == 1 ? "Free trial: 1 day left" : "Free trial: \(daysLeft) days left"
        case nil:
            return nil
        }
    }

    private func show(_ text: String) {
        message = text
        announce(text)
    }
}
