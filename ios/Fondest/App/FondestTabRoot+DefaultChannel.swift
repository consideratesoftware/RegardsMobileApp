import Foundation

extension RegardsTabRoot {
    /// The Settings "Default channel" row, composed like the factories in
    /// `RegardsApp.swift` so a test can reach the composition. It lives in its
    /// own file because `RegardsApp.swift` is near SwiftLint's 500-line limit.
    ///
    /// A new default rewrites contacts' channels, so the pass runs after it
    /// through the runtime's one `SchedulingPass` (§9 "channel change"). A
    /// locked pick opens the paywall and writes nothing (TF-14).
    @MainActor
    static func makeDefaultChannelViewModel(
        runtime: AppRuntime,
        waitForReconciliation: @escaping @MainActor () async -> Bool = { false },
        entitlement: EntitlementStore? = nil
    ) -> DefaultChannelViewModel {
        DefaultChannelViewModel(
            profile: runtime.environment.profile,
            contacts: runtime.environment.contacts,
            reschedule: { try await runtime.scheduler.runFull() },
            waitForReconciliation: waitForReconciliation,
            entitlement: entitlement
        )
    }
}
