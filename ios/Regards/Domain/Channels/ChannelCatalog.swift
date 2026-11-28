import Foundation

/// Static metadata describing how each channel is validated and deep-linked
/// (ARCHITECTURE.md §8).
public enum ChannelValueKind: Sendable, Equatable {
    case phoneE164
    case phoneOrEmail
    case email
    case handle
    case vanityOrURL
    case usernameWithOptionalID
    case arbitraryURL
    case none
}

public struct ChannelMetadata: Sendable, Equatable {
    public let channel: Channel
    public let valueKind: ChannelValueKind
    public let helpText: String

    public init(channel: Channel, valueKind: ChannelValueKind, helpText: String) {
        self.channel = channel
        self.valueKind = valueKind
        self.helpText = helpText
    }
}

public enum ChannelCatalog {

    public static func metadata(for channel: Channel) -> ChannelMetadata {
        switch channel {
        case .phoneCall:
            return .init(channel: channel, valueKind: .phoneE164,
                         helpText: "Phone number in international format.")
        case .sms:
            return .init(channel: channel, valueKind: .phoneE164,
                         helpText: "Phone number — iMessage routes automatically if available.")
        case .facetime:
            return .init(channel: channel, valueKind: .phoneOrEmail,
                         helpText: "Phone number or Apple ID email.")
        case .email:
            return .init(channel: channel, valueKind: .email,
                         helpText: "Email address, RFC 5322 format.")
        case .whatsapp:
            return .init(channel: channel, valueKind: .phoneE164,
                         helpText: "Phone number registered with WhatsApp.")
        case .telegram:
            return .init(channel: channel, valueKind: .handle,
                         helpText: "Username, with or without the @ (e.g. '@alexc').")
        case .signal:
            return .init(channel: channel, valueKind: .phoneE164,
                         helpText: "Phone number registered with Signal.")
        case .messenger:
            return .init(channel: channel, valueKind: .handle,
                         helpText: "Messenger username or full https://m.me/… link.")
        case .instagramDM:
            return .init(channel: channel, valueKind: .handle,
                         helpText: "Instagram username, with or without the @.")
        case .linkedinMsg:
            return .init(channel: channel, valueKind: .vanityOrURL,
                         helpText: "Vanity handle (e.g. 'alex-chen') or full profile URL.")
        case .discord:
            return .init(channel: channel, valueKind: .usernameWithOptionalID,
                         helpText: "Discord username; optional user ID enables direct DM links.")
        case .inPerson:
            return .init(channel: channel, valueKind: .none,
                         helpText: "No deep link — the reminder fires as a nudge.")
        case .custom:
            return .init(channel: channel, valueKind: .arbitraryURL,
                         helpText: "Any URL — Slack, Teams, Matrix, etc.")
        }
    }

    // MARK: - Validation

    public static func validate(value: String, for channel: Channel) -> Bool {
        let stripped = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch metadata(for: channel).valueKind {
        case .phoneE164:
            return isPhoneE164(stripped)
        case .phoneOrEmail:
            return isPhoneE164(stripped) || isEmail(stripped)
        case .email:
            return isEmail(stripped)
        case .handle:
            switch channel {
            case .telegram, .instagramDM:
                return normalizedHandle(stripped) != nil
            case .messenger:
                return normalizedMessengerHandle(stripped) != nil
            default:
                return isHandle(stripped)
            }
        case .vanityOrURL:
            return isHandle(stripped) || URL(string: stripped)?.scheme != nil
        case .usernameWithOptionalID:
            return !stripped.isEmpty
        case .arbitraryURL:
            guard let url = URL(string: stripped), let scheme = url.scheme else { return false }
            return !scheme.isEmpty
        case .none:
            return true
        }
    }

    /// Accepts E.164 (`+15551234567`) or the same ASCII digits with common
    /// visual separators. Alphabetic extensions and non-ASCII numerals stay
    /// available as raw contact data but never become deep-link values.
    public static func isPhoneE164(_ value: String) -> Bool {
        let stripped = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripped.first == "+",
              stripped.dropFirst().allSatisfy({ character in
                  "0123456789".contains(character)
                      || character.isWhitespace
                      || "()-./".contains(character)
              }) else { return false }
        let normalized = normalizedPhone(stripped)
        guard normalized.hasPrefix("+") else { return false }
        let digits = normalized.dropFirst()
        return (7...15).contains(digits.count)
            && digits.allSatisfy { "0123456789".contains($0) }
    }

    /// Strips separators and parens; preserves a leading `+`.
    public static func normalizedPhone(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            if ch == "+" && out.isEmpty { out.append(ch) }
            else if ch.isNumber { out.append(ch) }
        }
        return out
    }

    /// Minimal RFC 5322-ish email check — good enough for user-input
    /// validation, not a full parser.
    public static func isEmail(_ value: String) -> Bool {
        guard let at = value.firstIndex(of: "@") else { return false }
        let local = value[..<at]
        let domain = value[value.index(after: at)...]
        guard !local.isEmpty, !domain.isEmpty else { return false }
        guard domain.contains(".") else { return false }
        guard at == value.lastIndex(of: "@") else { return false }
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._+-@")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// The first E.164-parseable phone in `phoneNumbers`, or `""` if none
    /// qualifies. Single source of truth for "primary phone" selection:
    /// `ContactsImporter.map` (first-launch import) and `ContactsReconciler`
    /// (re-deriving a stale `preferredChannelValue`) both need the exact
    /// same rule, and R8 is the reminder of what happens when two call
    /// sites hand-roll the same selection independently and quietly drift.
    public static func primaryPhone(in phoneNumbers: [String]) -> String {
        phoneNumbers.first(where: isPhoneE164) ?? ""
    }

    /// The first catalog-valid email in `emailAddresses`, or `""` if none
    /// qualifies. Same "single source of truth" rationale as `primaryPhone`.
    public static func primaryEmail(in emailAddresses: [String]) -> String {
        emailAddresses.first { validate(value: $0, for: .email) } ?? ""
    }

    /// The channel and value a contact card gives a contact under the user's
    /// default channel (R58). One rule for the importer, the reconciler's
    /// insert path and Settings. A phone channel takes the first valid phone;
    /// `.email` takes the first valid email; `.facetime` takes a phone, then
    /// an email. When the default has no value on this card, the card falls
    /// back to a phone under `.sms`, then an email under `.email`. A card
    /// with a phone or email that is not usable keeps the legacy empty-value
    /// shape: `.email` when it only has emails, otherwise the default phone
    /// channel (`.sms`, or the default if it is a phone channel).
    /// Every non-empty value returned passes `validate` for its channel.
    public static func derivedPreferred(
        phoneNumbers: [String],
        emailAddresses: [String],
        defaultChannel: Channel
    ) -> (channel: Channel, value: String) {
        let phone = primaryPhone(in: phoneNumbers)
        let email = primaryEmail(in: emailAddresses)
        let phoneChannel: Channel = [.sms, .phoneCall, .whatsapp, .signal, .facetime].contains(defaultChannel)
            ? defaultChannel : .sms
        switch defaultChannel {
        case .email:
            if !email.isEmpty { return (.email, email) }
            if !phone.isEmpty { return (.sms, phone) }
        default:
            if !phone.isEmpty { return (phoneChannel, phone) }
            if !email.isEmpty {
                return (defaultChannel == .facetime ? .facetime : .email, email)
            }
        }
        if !emailAddresses.isEmpty && phoneNumbers.isEmpty { return (.email, "") }
        return (phoneChannel, "")
    }

    /// The channel half of `derivedPreferred`.
    public static func derivedPreferredChannel(
        phoneNumbers: [String],
        emailAddresses: [String],
        defaultChannel: Channel
    ) -> Channel {
        derivedPreferred(
            phoneNumbers: phoneNumbers, emailAddresses: emailAddresses, defaultChannel: defaultChannel
        ).channel
    }

    public static func isHandle(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func normalizedHandle(_ value: String) -> String? {
        let stripped = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = stripped.hasPrefix("@") ? String(stripped.dropFirst()) : stripped
        return isHandle(handle) ? handle : nil
    }

    static func normalizedMessengerHandle(_ value: String) -> String? {
        if let handle = normalizedHandle(value) {
            return handle
        }

        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "m.me",
              components.query == nil,
              components.fragment == nil else {
            return nil
        }

        let pathComponents = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard pathComponents.count == 1 else { return nil }
        return normalizedHandle(String(pathComponents[0]))
    }
}
