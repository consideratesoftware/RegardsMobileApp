import Foundation

extension RegardsTabRoot {
    /// Contact Detail's channel sheet model, built when the user taps Change.
    /// A pick runs the pass for that one contact (§9 "channel change → run").
    /// Composed here, like `makeContactWindowEditor`, because
    /// `RegardsApp.swift` is near SwiftLint's 500-line limit.
    @MainActor
    static func makeChannelChoiceViewModel(contact: Contact, runtime: AppRuntime) -> ChannelChoiceViewModel {
        ChannelChoiceViewModel(
            contact: contact,
            contacts: runtime.environment.contacts,
            profile: runtime.environment.profile,
            runPass: { try await runtime.scheduler.run(for: $0) }
        )
    }
}
