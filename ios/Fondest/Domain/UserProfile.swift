import Foundation

/// StoreKit-reflected entitlement tier (ARCHITECTURE.md §7, §4 revenue model).
public enum EntitlementTier: String, Codable, Sendable, CaseIterable {
    case free
    case trial
    case lifetime
}

/// Single-row app-level state (ARCHITECTURE.md §7).
public struct UserProfile: Sendable, Codable, Equatable, Hashable {
    public var onboardingCompletedAt: Date?
    public var entitlementTier: EntitlementTier
    public var entitlementRefreshedAt: Date
    public var trialStartedAt: Date?
    /// The channel the importer and reconciler give a contact whose channel
    /// comes from their contact card (R58). Always one of `Channel.defaultChoices`.
    public var defaultChannel: Channel

    public init(
        onboardingCompletedAt: Date? = nil,
        entitlementTier: EntitlementTier = .free,
        entitlementRefreshedAt: Date = Date(),
        trialStartedAt: Date? = nil,
        defaultChannel: Channel = .sms
    ) {
        self.onboardingCompletedAt = onboardingCompletedAt
        self.entitlementTier = entitlementTier
        self.entitlementRefreshedAt = entitlementRefreshedAt
        self.trialStartedAt = trialStartedAt
        self.defaultChannel = defaultChannel
    }
}
