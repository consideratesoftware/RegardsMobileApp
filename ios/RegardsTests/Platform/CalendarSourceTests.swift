import EventKit
import Foundation
import Testing
@testable import Regards

/// The EventKit adapter's pure parts (TF-12): the status mirror, the
/// month-day of an all-day start, the leap-day series rule and the read spans.
/// `EKEventStore` can't be filled with events in a unit test, so the read
/// itself is a device check.
struct CalendarSourceTests {
    private static func date(_ text: String, zone: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        let timeZone: TimeZone = try #require(TimeZone(identifier: zone))
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return try #require(formatter.date(from: text))
    }

    @Test("Every EventKit status maps, and only full access reads")
    func translateMapsEveryStatus() throws {
        // Raw values, so the test names no deprecated case: 3 is both the iOS 16
        // `.authorized` and `.fullAccess`.
        let expected: [Int: CalendarAuthorizationStatus] = [
            0: .notDetermined, 1: .restricted, 2: .denied, 3: .fullAccess, 4: .writeOnly,
        ]
        for (raw, status) in expected {
            let ekStatus = try #require(EKAuthorizationStatus(rawValue: raw))
            #expect(EKCalendarSource.translate(ekStatus) == status, "raw \(raw)")
        }
        #expect(EKCalendarSource.translate(.fullAccess) == .fullAccess)
        #expect(EKCalendarSource.translate(.writeOnly) == .writeOnly)
    }

    /// Mar 8 2026 is the US spring-forward day: midnight exists, and the day has 23 hours.
    @Test("An all-day start on a DST day keeps its month-day")
    func allDayStartOnADSTDayKeepsItsMonthDay() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let start = try Self.date("2026-03-08 00:00", zone: "America/Los_Angeles")

        #expect(EKCalendarSource.monthDay(ofAllDayStart: start, timeZone: zone) == MonthDay(month: 3, day: 8))
        let fallBack = try Self.date("2026-11-01 00:00", zone: "America/Los_Angeles")
        #expect(EKCalendarSource.monthDay(ofAllDayStart: fallBack, timeZone: zone) == MonthDay(month: 11, day: 1))
    }

    /// 366 days, so every yearly series shows once. Fails on old code, which read 4 years of every calendar.
    @Test("The read covers the start of today through 366 days later")
    func readRangeCoversTodayThrough366Days() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let now = try Self.date("2026-12-31 22:30", zone: "America/New_York")

        let range = CalendarBirthday.readRange(now: now, timeZone: zone)

        #expect(range.start == (try Self.date("2026-12-31 00:00", zone: "America/New_York")))
        #expect(range.end == (try Self.date("2028-01-01 00:00", zone: "America/New_York")))
    }

    /// The span from 2026-12-31 has no Feb 29, so the next one is read on its own: 2028-02-29.
    @Test("The leap-day read is the first Feb 29 at or after the start")
    func leapDayIsTheFirstFeb29AtOrAfterTheStart() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let ny = "America/New_York"

        let leap = try #require(CalendarBirthday.leapDay(
            onOrAfter: try Self.date("2026-12-31 00:00", zone: ny), timeZone: zone))
        #expect(leap.start == (try Self.date("2028-02-29 00:00", zone: ny)))
        #expect(leap.end == (try Self.date("2028-03-01 00:00", zone: ny)))
        let onTheDay = try #require(CalendarBirthday.leapDay(
            onOrAfter: try Self.date("2028-02-29 00:00", zone: ny), timeZone: zone))
        #expect(onTheDay.start == (try Self.date("2028-02-29 00:00", zone: ny)))
        let after = try #require(CalendarBirthday.leapDay(
            onOrAfter: try Self.date("2028-03-01 00:00", zone: ny), timeZone: zone))
        #expect(after.start == (try Self.date("2032-02-29 00:00", zone: ny)))
        // 2100 is a common year.
        let century = try #require(CalendarBirthday.leapDay(
            onOrAfter: try Self.date("2097-01-01 00:00", zone: ny), timeZone: zone))
        #expect(century.start == (try Self.date("2104-02-29 00:00", zone: ny)))
    }

    /// RRULE expansion skips Feb 29 in a common year, so a read from 2027-03-01 sees only 2028's occurrence.
    @Test("A leap-day series keeps Feb 29")
    func leapDaySeriesKeepsFeb29() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let occurrences = [
            EKCalendarSource.SeriesOccurrence(
                identifier: "leap", start: try Self.date("2028-02-29 00:00", zone: "America/New_York"), timeZone: zone),
        ]

        #expect(EKCalendarSource.seriesMonthDays(occurrences) == ["leap": MonthDay(month: 2, day: 29)])
    }

    /// Some calendars show a Feb 29 series on Feb 28 in a common year. The first occurrence alone gives 02-28.
    @Test("A series shown on Feb 28 in common years keeps Feb 29")
    func seriesShownOnFeb28InCommonYearsKeepsFeb29() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let occurrences = try ["2027-02-28 00:00", "2028-02-29 00:00", "2029-02-28 00:00"].map {
            EKCalendarSource.SeriesOccurrence(
                identifier: "leap", start: try Self.date($0, zone: "America/New_York"), timeZone: zone)
        } + [
            EKCalendarSource.SeriesOccurrence(
                identifier: "june", start: try Self.date("2027-06-12 00:00", zone: "America/New_York"), timeZone: zone),
        ]

        #expect(EKCalendarSource.seriesMonthDays(occurrences) == [
            "leap": MonthDay(month: 2, day: 29),
            "june": MonthDay(month: 6, day: 12),
        ])
    }
}
