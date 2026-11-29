import SwiftUI

extension RegardsTabRoot {
    /// Nil billing gives no store, so the tab root and Settings show today's
    /// UI. The store reads the trial start from the runtime's profile and
    /// uses the runtime's clock, the same clock every screen uses.
    @MainActor
    static func makeEntitlementStore(billing: (any Billing)?, runtime: AppRuntime) -> EntitlementStore? {
        billing.map { EntitlementStore(billing: $0, profile: runtime.environment.profile, clock: runtime.clock) }
    }
}

/// The tab root's entitlement wiring: the trial-ended banner above every tab
/// while the tier is free, the paywall sheet, the first read and update
/// listener, a refresh on every foreground, and a refresh when a trial day
/// or the trial ends while the app stays open. The tier can change
/// while the app is in the background (a refund, an Ask to Buy approval, a
/// purchase on another device). A nil store changes nothing.
struct EntitlementChrome: ViewModifier {
    let store: EntitlementStore?
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder
    func body(content: Content) -> some View {
        if let store {
            // The banner sits above the tab view, so every tab and every
            // pushed screen lays out below it. A top safeAreaInset left
            // pushed screens' navigation bars under the banner, which
            // covered Back and Edit. An unread tier never shows it.
            VStack(spacing: 0) {
                if store.isLocked {
                    TrialEndedBanner { store.requestPaywall() }
                }
                content
            }
            .sheet(isPresented: Binding(
                get: { store.isPaywallPresented },
                set: { store.isPaywallPresented = $0 }
            )) {
                NavigationStack {
                    PaywallScreen(store: store)
                }
            }
            .task { await store.start() }
            // A trial can end while the app stays in the foreground.
            .task(id: store.tier == .trial ? store.trialEndsAt : nil) {
                await store.refreshAtTrialDeadlines()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await store.refresh() }
            }
        } else {
            content
        }
    }
}
