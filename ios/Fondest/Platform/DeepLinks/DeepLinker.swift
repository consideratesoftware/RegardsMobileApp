import SwiftUI
import UIKit

/// The adapter between a built channel URL and iOS (ARCHITECTURE.md §5, §8,
/// §12). Two closures, so tests and UI tests can stand in for
/// `UIApplication` without a protocol.
///
/// `canOpen` is asked for `.discord` only: that is the one channel whose
/// scheme is declared in `LSApplicationQueriesSchemes`. Every other channel
/// is a universal https link, or a system scheme iOS opens itself, and the
/// app never probes which apps are installed (§8 privacy).
///
/// `open` returns what iOS reports: true when the URL was handled.
public struct DeepLinker: Sendable {
    public var canOpen: @MainActor @Sendable (URL) -> Bool
    public var open: @MainActor @Sendable (URL) async -> Bool

    public init(
        canOpen: @escaping @MainActor @Sendable (URL) -> Bool,
        open: @escaping @MainActor @Sendable (URL) async -> Bool
    ) {
        self.canOpen = canOpen
        self.open = open
    }

    /// Production: `UIApplication`.
    public static let live = DeepLinker(
        canOpen: { UIApplication.shared.canOpenURL($0) },
        open: { await UIApplication.shared.open($0) }
    )

    /// `live` in Release. In Debug, `REGARDS_UI_TEST_DEEP_LINKS=opens` or
    /// `fails` swaps in a stub, so a UI test never leaves the app.
    public static var forCurrentProcess: DeepLinker {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["REGARDS_UI_TEST_DEEP_LINKS"] {
        case "opens": return DeepLinker(canOpen: { _ in true }, open: { _ in true })
        case "fails": return DeepLinker(canOpen: { _ in true }, open: { _ in false })
        default: break
        }
        #endif
        return .live
    }
}

extension EnvironmentValues {
    /// Every screen reads this; no root injection is needed. Debug UI tests
    /// choose the stub through `REGARDS_UI_TEST_DEEP_LINKS`.
    @Entry var deepLinker: DeepLinker = .forCurrentProcess
}
