import SwiftUI

/// Settings' "Lifetime access" card and, once lifetime, the "Support" card
/// with the tips (ARCHITECTURE.md §4). Restore stays in every tier (§4,
/// §20 rejection playbook d): in lifetime it still runs `AppStore.sync()`,
/// which also brings back bought tips.
struct PurchaseSection: View {
    let store: EntitlementStore
    @State private var restoreViewModel: PurchaseViewModel
    @State private var tipsViewModel: PurchaseViewModel

    init(store: EntitlementStore) {
        self.store = store
        _restoreViewModel = State(initialValue: PurchaseViewModel(store: store, productIDs: []))
        _tipsViewModel = State(initialValue: PurchaseViewModel(store: store, productIDs: BillingProductID.tips))
    }

    private var isLifetime: Bool { store.tier == .lifetime }

    var body: some View {
        SectionHeader("Lifetime access")
        RegardsCard {
            VStack(spacing: 0) {
                if let status = PurchaseViewModel.statusLine(tier: store.tier, daysLeft: store.trialDaysLeft) {
                    Text(status)
                        .font(.body.weight(.medium))
                        .foregroundStyle(RegardsDS.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("settings.lifetime-status")
                    Hair(inset: 16)
                }
                if !isLifetime {
                    actionRow(
                        id: "settings.unlock",
                        title: "Unlock lifetime access",
                        subtitle: "Pay once. No subscription."
                    ) {
                        store.requestPaywall()
                    }
                    Hair(inset: 16)
                }
                actionRow(
                    id: "settings.restore",
                    title: "Restore purchases",
                    subtitle: "Finds purchases made with this Apple Account."
                ) {
                    Task { await restoreViewModel.restore() }
                }
                .disabled(restoreViewModel.isBusy)
            }
        }
        // Tips load only once they show (§4 "post-purchase only").
        .task(id: isLifetime) {
            if isLifetime { await tipsViewModel.load() }
        }
        if let message = restoreViewModel.message {
            footnote(message, id: "settings.restore.message")
        }

        if isLifetime {
            SectionHeader("Support")
            RegardsCard {
                tips
            }
            footnote("Tips are optional and unlock nothing.", id: "settings.support.note")
            if let message = tipsViewModel.message {
                footnote(message, id: "settings.support.message")
            }
        }
    }

    @ViewBuilder
    private var tips: some View {
        switch tipsViewModel.loadState {
        case .loading:
            Text("Loading tips…")
                .font(.body)
                .foregroundStyle(RegardsDS.muted)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
        case .failed:
            VStack(spacing: 0) {
                Text(PurchaseViewModel.loadFailedText)
                    .font(.body)
                    .foregroundStyle(RegardsDS.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                Hair(inset: 16)
                actionRow(id: "settings.support.retry", title: "Try Again", subtitle: nil) {
                    Task { await tipsViewModel.load() }
                }
            }
        case .loaded(let products):
            VStack(spacing: 0) {
                ForEach(Array(products.enumerated()), id: \.element.id) { index, product in
                    if index > 0 { Hair(inset: 16) }
                    tipRow(product)
                }
            }
        }
    }

    @ViewBuilder
    private func tipRow(_ product: BillingProduct) -> some View {
        switch tipsViewModel.rowState(for: product.id) {
        case .owned:
            // Text, not a button: a bought non-consumable can't be bought
            // again, so a control here would be inert.
            Text("\(product.displayName). Thank you.")
                .font(.body)
                .foregroundStyle(RegardsDS.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .accessibilityIdentifier("settings.tip.\(product.id)")
        case .available:
            Button {
                Task { await tipsViewModel.buy(product.id) }
            } label: {
                HStack {
                    Text(product.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(RegardsDS.ink)
                    Spacer()
                    Text(product.displayPrice)
                        .font(.body)
                        .foregroundStyle(RegardsDS.accentInk)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(tipsViewModel.isBusy)
            .accessibilityIdentifier("settings.tip.\(product.id)")
            .accessibilityLabel("\(product.displayName), \(product.displayPrice)")
        }
    }

    private func actionRow(
        id: String,
        title: String,
        subtitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(RegardsDS.accentInk)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(RegardsDS.muted)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle ?? "")
    }

    private func footnote(_ text: String, id: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(RegardsDS.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .accessibilityIdentifier(id)
    }
}
