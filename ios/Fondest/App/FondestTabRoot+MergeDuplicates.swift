import Foundation

extension RegardsTabRoot {
    /// Merge Duplicates, composed like the factories in `RegardsApp.swift` so
    /// `AppRuntimeTests` can reach it. Merge and unmerge run through the
    /// runtime's one `SchedulingPass`, and a locked write opens the paywall
    /// (TF-10, TF-14). In its own file because `RegardsApp.swift` is near
    /// SwiftLint's 500-line limit.
    @MainActor
    static func makeMergeDuplicatesViewModel(
        runtime: AppRuntime,
        entitlement: EntitlementStore? = nil
    ) -> MergeDuplicatesViewModel {
        MergeDuplicatesViewModel(
            contacts: runtime.environment.contacts,
            groups: runtime.environment.groups,
            scheduler: runtime.scheduler,
            entitlement: entitlement,
            clock: runtime.clock
        )
    }
}
