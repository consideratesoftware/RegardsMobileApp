import EventKit
import Foundation
import Testing
@testable import Fondest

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

/// The off-pool helper `EKCalendarSource` runs every store call through (`runOffCooperativePool`), on a
/// private serial queue as the source does. No test touches a real calendar.
extension CalendarSourceTests {
    struct WorkFailed: Error, Equatable {}

    /// Enter and exit marks from work on GCD threads.
    /// `@unchecked Sendable` invariant: `marks` is read and written only inside `lock`.
    final class Marks: @unchecked Sendable {
        private let lock = NSLock()
        private var marks: [String] = []
        func add(_ mark: String) { lock.withLock { marks.append(mark) } }
        var all: [String] { lock.withLock { marks } }
    }

    @Test("The off-pool helper returns the work's result")
    func offPoolHelperReturnsTheWorkResult() async throws {
        let queue = DispatchQueue(label: "calendar-source-test")

        let value = try await runOffCooperativePool(on: queue) { 42 }

        #expect(value == 42)
    }

    @Test("The off-pool helper rethrows the work's error")
    func offPoolHelperRethrowsTheWorkError() async {
        let queue = DispatchQueue(label: "calendar-source-test")

        await #expect(throws: WorkFailed()) {
            try await runOffCooperativePool(on: queue) { () throws -> Int in throw WorkFailed() }
        }
    }

    /// The `requestAccess` shape: the start returns at once, and a callback from another queue 50 ms later
    /// finishes the call.
    @Test("Started work resumes with its later callback")
    func startedWorkResumesWithItsLaterCallback() async throws {
        let queue = DispatchQueue(label: "calendar-source-test")

        let value: Int = try await runOffCooperativePool(on: queue, starting: { finish in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { finish(.success(7)) }
        })

        #expect(value == 7)
    }

    /// The `requestAccess` error path: a completion with an error throws that error.
    @Test("Started work bridges the callback's error")
    func startedWorkBridgesTheCallbackError() async {
        let queue = DispatchQueue(label: "calendar-source-test")

        await #expect(throws: WorkFailed()) {
            let _: Void = try await runOffCooperativePool(on: queue, starting: { finish in
                finish(.failure(WorkFailed()))
            })
        }
    }

    /// 2 calls at once on one serial queue run one after the other, as `EKCalendarSource`'s store calls do.
    /// Fails when the queue is concurrent: the marks read enter, enter, exit, exit.
    @Test("Work on one serial queue never overlaps")
    func workOnOneSerialQueueNeverOverlaps() async throws {
        let queue = DispatchQueue(label: "calendar-source-test")
        let marks = Marks()
        @Sendable func work() {
            marks.add("enter")
            Thread.sleep(forTimeInterval: 0.05)
            marks.add("exit")
        }

        async let first: Void = runOffCooperativePool(on: queue) { work() }
        async let second: Void = runOffCooperativePool(on: queue) { work() }
        _ = try await (first, second)

        #expect(marks.all == ["enter", "exit", "enter", "exit"])
    }
}
