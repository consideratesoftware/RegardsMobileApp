import Foundation

/// Communication channels the V1 catalog supports (ARCHITECTURE.md §8).
///
/// Adding a channel requires an app update because iOS `canOpenURL` needs the
/// scheme declared in `LSApplicationQueriesSchemes` (populated in Phase 1 —
/// this enum is the source of truth for that list).
public enum Channel: String, CaseIterable, Codable, Sendable, Hashable {
    case phoneCall    = "phone_call"
    case sms          = "sms"
    case facetime     = "facetime"
    case email        = "email"
    case whatsapp     = "whatsapp"
    case telegram     = "telegram"
    case signal       = "signal"
    case messenger    = "messenger"
    case instagramDM  = "instagram_dm"
    case linkedinMsg  = "linkedin_msg"
    case discord      = "discord"
    case inPerson     = "in_person"
    case custom       = "custom"

    /// The channels Contacts data can fill, offered as the global default
    /// (R58). `.sms` is first because it is the default.
    public static let defaultChoices: [Channel] = [.sms, .phoneCall, .facetime, .whatsapp, .signal, .email]

    /// Human-readable name used in rows, detail screens, and deep-link CTAs.
    public var displayName: String {
        switch self {
        case .phoneCall:   return "Call"
        case .sms:         return "Text"
        case .facetime:    return "FaceTime"
        case .email:       return "Email"
        case .whatsapp:    return "WhatsApp"
        case .telegram:    return "Telegram"
        case .signal:      return "Signal"
        case .messenger:   return "Messenger"
        case .instagramDM: return "Instagram"
        case .linkedinMsg: return "LinkedIn"
        case .discord:     return "Discord"
        case .inPerson:    return "In person"
        case .custom:      return "Custom"
        }
    }

    /// Whether this channel is available on iOS. (Always true here — the
    /// catalog only lists iOS-supported channels; see §8.)
    public var isAvailableOnIOS: Bool { true }

    /// What opening this channel for `name` does, as a verb phrase for hints
    /// and docs: "call Padmé Amidala", "open WhatsApp with Leia Organa".
    /// `.phoneCall`, `.facetime`, `.sms` and `.email` are native system
    /// actions with their own verb; every other channel reads "open <app>
    /// with <name>". `.inPerson` has no deep link (`ChannelCatalog.metadata`),
    /// so it returns nil.
    ///
    /// The switch is exhaustive on purpose, like every other `Channel`
    /// switch: a new §8 channel must choose its phrase here.
    /// `ChannelActionPhraseTests` pins one exact string per case.
    public func actionPhrase(for name: String) -> String? {
        switch self {
        case .phoneCall:  return "call \(name)"
        case .facetime:   return "FaceTime \(name)"
        case .sms:        return "text \(name)"
        case .email:      return "email \(name)"
        case .whatsapp, .telegram, .signal, .messenger, .instagramDM, .linkedinMsg, .discord, .custom:
            return "open \(displayName) with \(name)"
        case .inPerson:   return nil
        }
    }
}
