import Foundation
import StoreKit

/// The production `Billing`, and the only file in the app that imports
/// StoreKit. Everything runs on the device through StoreKit 2: no server and
/// no networking code of ours (ARCHITECTURE.md §4, §11).
///
/// Unverified transactions never count, so they never unlock.
@MainActor
final class StoreKitBilling: Billing {
    func products(_ ids: [String]) async throws -> [BillingProduct] {
        let products = try await Product.products(for: ids)
        return products.map {
            BillingProduct(id: $0.id, displayName: $0.displayName, displayPrice: $0.displayPrice)
        }
    }

    func purchase(_ id: String) async -> PurchaseOutcome {
        do {
            guard let product = try await Product.products(for: [id]).first else { return .failed }
            switch try await product.purchase(options: []) {
            case .success(.verified(let transaction)):
                // A non-consumable stays in `currentEntitlements` after it is
                // finished, so finishing first loses nothing.
                await transaction.finish()
                return .purchased
            case .success(.unverified):
                return .failed
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    func ownedProductIDs() async -> Set<String> {
        var owned: Set<String> = []
        // `currentEntitlements(for:)` is iOS 18.4+, so this reads them all.
        for await result in Transaction.currentEntitlements {
            let isVerified: Bool
            if case .verified = result { isVerified = true } else { isVerified = false }
            // The payload is read only to filter it; `counts` drops it unless verified.
            let transaction = result.unsafePayloadValue
            guard Self.counts(isVerified: isVerified, revocationDate: transaction.revocationDate) else { continue }
            owned.insert(transaction.productID)
        }
        return owned
    }

    /// An entitlement counts only when it is verified and not revoked (a
    /// refund sets the revocation date). Pure, so the default unit suite
    /// tests it without StoreKit.
    nonisolated static func counts(isVerified: Bool, revocationDate: Date?) -> Bool {
        isVerified && revocationDate == nil
    }

    /// Entitlements are cached on the device, so an owned lifetime unlock is
    /// `restored` even when the sync failed.
    nonisolated static func restoreOutcome(ownsLifetime: Bool, syncFailed: Bool) -> RestoreOutcome {
        if ownsLifetime { return .restored }
        return syncFailed ? .failed : .nothingToRestore
    }

    /// Only a verified production app transaction counts. Xcode, sandbox and
    /// TestFlight dates are ignored, so tests stay deterministic and testers
    /// are judged by their profile date.
    func firstDownloadDate() async -> Date? {
        do {
            guard case .verified(let app) = try await AppTransaction.shared, app.environment == .production else {
                return nil
            }
            return app.originalPurchaseDate
        } catch {
            // No app transaction (offline first launch, a Simulator build):
            // the profile's trial start is the only input, which is safe.
            return nil
        }
    }

    /// `AppStore.sync()` then a re-read. A sync error other than a cancel
    /// still re-reads, because entitlements are cached on the device: the
    /// outcome is `failed` only when nothing was found and the sync failed.
    func restore() async -> RestoreOutcome {
        var syncFailed = false
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            syncFailed = true
        }
        let ownsLifetime = await ownedProductIDs().contains(BillingProductID.lifetime)
        return Self.restoreOutcome(ownsLifetime: ownsLifetime, syncFailed: syncFailed)
    }

    /// Finishes every verified transaction and yields once for it. The task
    /// ends when the consumer stops iterating.
    func transactionUpdates() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    guard case .verified(let transaction) = result else { continue }
                    await transaction.finish()
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
