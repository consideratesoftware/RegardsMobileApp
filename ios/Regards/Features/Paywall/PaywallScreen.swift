import SwiftUI

/// The lifetime unlock sheet (ARCHITECTURE.md §4). It opens from Settings'
/// "Unlock lifetime access" and closes itself once the tier reads lifetime,
/// whether that came from this sheet's purchase, a restore, or an Ask to Buy
/// approval that arrived later.
struct PaywallScreen: View {
    @State private var viewModel: PurchaseViewModel
    private let store: EntitlementStore

    init(store: EntitlementStore) {
        self.store = store
        _viewModel = State(initialValue: PurchaseViewModel(store: store, productIDs: [BillingProductID.lifetime]))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Unlock lifetime access")
                    .font(.system(.largeTitle, weight: .bold))
                    .foregroundStyle(RegardsDS.ink)
                    .accessibilityAddTraits(.isHeader)
                if let status = PurchaseViewModel.statusLine(tier: store.tier, daysLeft: store.trialDaysLeft) {
                    Text(status)
                        .font(.body.weight(.medium))
                        .foregroundStyle(RegardsDS.accentInk)
                        .accessibilityIdentifier("paywall.status")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Pay once. No subscription.")
                    Text("Your contacts and history stay on this device.")
                    Text("After the trial, changing your setup needs the unlock.")
                }
                .font(.body)
                .foregroundStyle(RegardsDS.ink)

                unlockControl

                Button("Restore Purchases") {
                    Task { await viewModel.restore() }
                }
                .font(.body.weight(.medium))
                .foregroundStyle(RegardsDS.accentInk)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .disabled(viewModel.isBusy)
                .accessibilityIdentifier("paywall.restore")

                if let message = viewModel.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(RegardsDS.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("paywall.message")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(RegardsDS.background.ignoresSafeArea())
        .accessibilityIdentifier("screen.paywall")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Not now") { store.isPaywallPresented = false }
                    .accessibilityIdentifier("paywall.not-now")
            }
        }
        .task { await viewModel.load() }
        .onChange(of: store.tier) { _, tier in
            guard tier == .lifetime else { return }
            // A buy or restore from this sheet has announced its own result.
            // An approval that arrived on its own has not.
            if !viewModel.isBusy {
                AccessibilityNotification.Announcement(PurchaseViewModel.unlockedText).post()
            }
            store.isPaywallPresented = false
        }
    }

    @ViewBuilder
    private var unlockControl: some View {
        switch viewModel.loadState {
        case .loading:
            primaryButton("Loading price…", id: "paywall.unlock") {}
                .disabled(true)
        case .loaded(let products):
            if let product = products.first {
                primaryButton("Unlock for \(product.displayPrice)", id: "paywall.unlock") {
                    Task { await viewModel.buy(product.id) }
                }
                .disabled(viewModel.isBusy)
            } else {
                loadFailure
            }
        case .failed:
            loadFailure
        }
    }

    private var loadFailure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(PurchaseViewModel.loadFailedText)
                .font(.body)
                .foregroundStyle(RegardsDS.danger)
                .accessibilityIdentifier("paywall.load-failed")
            primaryButton("Try Again", id: "paywall.retry") {
                Task { await viewModel.load() }
            }
        }
    }

    private func primaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(RegardsDS.background)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RegardsDS.accentInk, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
