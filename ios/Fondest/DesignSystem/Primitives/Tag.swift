import SwiftUI

/// Pill-sized labeled tag. Ports the JSX `<Tag tone="...">` to SwiftUI.
public struct FondestTag: View {
    public enum Tone: Sendable {
        case neutral
        case accent
        case overdue
        case soon
    }

    public let text: String
    public let tone: Tone

    public init(_ text: String, tone: Tone = .neutral) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .kerning(0.1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule(style: .continuous))
            .accessibilityLabel(text)
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return FondestDS.ink
        case .accent:  return FondestDS.accentInk
        case .overdue: return FondestDS.danger
        case .soon:    return FondestDS.muted
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return FondestDS.hairSoft
        case .accent:  return FondestDS.accentSoft
        case .overdue: return FondestDS.accentSoft.opacity(0.6)
        case .soon:    return FondestDS.hairSoft
        }
    }
}
