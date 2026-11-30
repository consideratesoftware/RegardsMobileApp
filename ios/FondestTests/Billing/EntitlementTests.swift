import Foundation
import Testing
@testable import Regards

/// The pure tier rules (ARCHITECTURE.md §4, §7). Mutations each test catches
/// are named in its comment.
struct EntitlementTests {
    let start = Date(timeIntervalSince1970: 1_785_600_000)

    // Mutation: `<=` for `<` makes S+604_800 a trial.
    @Test("The trial ends exactly 604_800 seconds after it starts")
    func trialEndsExactlySevenDaysAfterStart() {
        #expect(Entitlement.tier(ownsLifetime: false, trialStart: start, now: start) == .trial)
        #expect(Entitlement.tier(ownsLifetime: false, trialStart: start, now: start + 604_799) == .trial)
        #expect(Entitlement.tier(ownsLifetime: false, trialStart: start, now: start + 604_800) == .free)
        #expect(Entitlement.trialEnd(start) == start + 604_800)
    }

    // Mutation: a nil start maps to free.
    @Test("An unknown trial start is a trial, at any time")
    func missingTrialStartIsTrial() {
        #expect(Entitlement.tier(ownsLifetime: false, trialStart: nil, now: start) == .trial)
        #expect(Entitlement.tier(ownsLifetime: false, trialStart: nil, now: .distantFuture) == .trial)
    }

    @Test("Lifetime wins over an expired trial and an unknown start")
    func lifetimeWinsOverExpiredTrial() {
        #expect(Entitlement.tier(ownsLifetime: true, trialStart: start, now: start + 30 * 86_400) == .lifetime)
        #expect(Entitlement.tier(ownsLifetime: true, trialStart: nil, now: start) == .lifetime)
    }

    // Mutation: `max` for `min` picks the profile date in the first case.
    @Test("The trial starts at the earlier of the profile and first-download dates")
    func earliestTrialStartWins() {
        let later = start + 86_400
        #expect(Entitlement.trialStart(profile: later, firstDownload: start) == start)
        #expect(Entitlement.trialStart(profile: start, firstDownload: later) == start)
        #expect(Entitlement.trialStart(profile: start, firstDownload: nil) == start)
        #expect(Entitlement.trialStart(profile: nil, firstDownload: start) == start)
        #expect(Entitlement.trialStart(profile: nil, firstDownload: nil) == nil)
    }

    // §13 DST case. Mutation: `Calendar.date(byAdding: .day, value: 7, ...)`
    // keeps 09:00 on the wall clock and makes the trial an hour short.
    @Test("A trial across spring-forward is 7 × 86_400 seconds, so 09:00 PST ends at 10:00 PDT")
    func trialAcrossSpringForwardIsSevenTimes86400Seconds() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dstStart = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 9)))
        let end = Entitlement.trialEnd(dstStart)
        #expect(end.timeIntervalSince(dstStart) == 7 * 86_400)
        let wallClock = calendar.dateComponents([.month, .day, .hour], from: end)
        #expect(wallClock.month == 3)
        #expect(wallClock.day == 12)
        #expect(wallClock.hour == 10)
        #expect(zone.isDaylightSavingTime(for: end))
        #expect(!zone.isDaylightSavingTime(for: dstStart))
    }

    @Test("Days left round up and stay within 0...7")
    func daysLeftRoundsUpAndClamps() {
        let end = Entitlement.trialEnd(start)
        #expect(Entitlement.trialDaysLeft(start: start, now: end - (6 * 86_400 + 3_600)) == 7)
        #expect(Entitlement.trialDaysLeft(start: start, now: end - 3 * 86_400) == 3)
        #expect(Entitlement.trialDaysLeft(start: start, now: end - 1) == 1)
        #expect(Entitlement.trialDaysLeft(start: start, now: end) == 0)
        #expect(Entitlement.trialDaysLeft(start: start, now: end + 86_400) == 0)
        #expect(Entitlement.trialDaysLeft(start: start, now: start - 86_400) == 7)
    }
}
