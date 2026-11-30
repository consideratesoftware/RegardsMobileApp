import SwiftUI
import UIKit

/// SwiftUI entry points for the design-system palette. Each property returns a
/// dynamic `Color` that resolves to the light or dark variant based on the
/// current `UITraitCollection.userInterfaceStyle` — one definition, works in
/// light + dark without callers having to branch.
///
/// Values live in `FondestPalette` (sRGB tuples) so the WCAG contrast tests in
/// `FondestTests` can assert every pair without re-instantiating SwiftUI.
public enum FondestDS {

    public static var background: Color { dynamic(FondestPalette.backgroundLight, FondestPalette.backgroundDark) }
    public static var surface: Color { dynamic(FondestPalette.surfaceLight, FondestPalette.surfaceDark) }
    public static var ink: Color { dynamic(FondestPalette.inkLight, FondestPalette.inkDark) }
    public static var muted: Color { dynamic(FondestPalette.mutedLight, FondestPalette.mutedDark) }
    public static var faint: Color { dynamic(FondestPalette.faintLight, FondestPalette.faintDark) }
    public static var hair: Color { dynamic(FondestPalette.hairLight, FondestPalette.hairDark) }
    public static var hairSoft: Color { dynamic(FondestPalette.hairSoftLight, FondestPalette.hairSoftDark) }
    public static var accent: Color { dynamic(FondestPalette.accentLight, FondestPalette.accentDark) }
    public static var accentSoft: Color { dynamic(FondestPalette.accentSoftLight, FondestPalette.accentSoftDark) }
    public static var accentInk: Color { dynamic(FondestPalette.accentInkLight, FondestPalette.accentInkDark) }
    public static var danger: Color { dynamic(FondestPalette.dangerLight, FondestPalette.dangerDark) }

    private static func dynamic(_ light: FondestPalette.SRGB,
                                _ dark: FondestPalette.SRGB) -> Color {
        Color(uiColor: UIColor { trait in
            let rgb = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb.red),
                           green: CGFloat(rgb.green),
                           blue: CGFloat(rgb.blue),
                           alpha: 1.0)
        })
    }
}
