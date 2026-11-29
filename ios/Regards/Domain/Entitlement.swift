import Foundation

/// The entitlement rules (ARCHITECTURE.md §4, §7). The tier is derived on
/// every read from 3 inputs and never stored: does StoreKit report a verified,
/// unrevoked lifetime purchase, when did the trial start, and what time is it.
public enum Entitlement {
    /// 7 days of absolute time (§7 `trialStartedAt + 7d > now`). A trial that
    /// crosses a DST change still lasts 604_800 seconds, so its wall-clock end
    /// moves by the change. That is the §7 rule, and it is the same instant on
    /// every device.
    public static let trialLength: TimeInterval = 604_800

    /// The earlier of the profile's first-launch date and the App Store
    /// first-download date. The second survives a reinstall, which writes a
    /// new profile; nil only when neither is known.
    public static func trialStart(profile: Date?, firstDownload: Date?) -> Date? {
        switch (profile, firstDownload) {
        case let (profile?, firstDownload?): min(profile, firstDownload)
        case let (profile?, nil): profile
        case let (nil, firstDownload?): firstDownload
        case (nil, nil): nil
        }
    }

    /// Lifetime wins. Otherwise the trial runs while `now` is before its end.
    /// A missing trial start is a trial: an unknown start never locks.
    public static func tier(ownsLifetime: Bool, trialStart: Date?, now: Date) -> EntitlementTier {
        if ownsLifetime { return .lifetime }
        guard let trialStart else { return .trial }
        return now < trialEnd(trialStart) ? .trial : .free
    }

    public static func trialEnd(_ start: Date) -> Date {
        start.addingTimeInterval(trialLength)
    }

    /// Whole days left, rounded up, so the last second reads "1 day left".
    /// Clamped to 0...7: an ended trial is 0 and a clock set before the start
    /// is 7.
    public static func trialDaysLeft(start: Date, now: Date) -> Int {
        let remaining = trialEnd(start).timeIntervalSince(now)
        let days = Int((remaining / 86_400).rounded(.up))
        return min(max(days, 0), 7)
    }
}
