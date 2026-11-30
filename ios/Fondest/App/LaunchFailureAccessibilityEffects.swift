import SwiftUI

struct LaunchFailureAccessibilityEffects {
    let announce: @MainActor (String) -> Void
    let didFocusRetry: @MainActor () -> Void
    let yieldControl: @MainActor () async -> Void

    init(
        announce: @escaping @MainActor (String) -> Void,
        didFocusRetry: @escaping @MainActor () -> Void,
        yieldControl: @escaping @MainActor () async -> Void = { await Task.yield() }
    ) {
        self.announce = announce
        self.didFocusRetry = didFocusRetry
        self.yieldControl = yieldControl
    }

    static let live = LaunchFailureAccessibilityEffects(
        announce: { AccessibilityNotification.Announcement($0).post() },
        didFocusRetry: {}
    )
}
