import EventKit
import Foundation

/// Permission state mirrored from `EKAuthorizationStatus`, so nothing outside
/// the Platform layer imports EventKit. Only `.fullAccess` can read events;
/// `.writeOnly` counts as off (§11 item 3).
public enum CalendarAuthorizationStatus: String, Sendable, Equatable {
    case notDetermined
    case denied
    case restricted
    case writeOnly
    case fullAccess
}

/// One birthday series from the device calendars (§9 "Annual recurrence").
/// Read for occasion reminders and never stored (§7). `contactIdentifier` is
/// the Contacts identifier a birthday-calendar event names, else nil.
public struct CalendarBirthday: Sendable, Equatable {
    public let contactIdentifier: String?
    public let title: String
    public let monthDay: MonthDay

    public init(contactIdentifier: String?, title: String, monthDay: MonthDay) {
        self.contactIdentifier = contactIdentifier
        self.title = title
        self.monthDay = monthDay
    }

    /// The span a read covers: the start of today in `timeZone` through 366
    /// days later, so every yearly series has an occurrence in it. EventKit
    /// expands every recurring event of every calendar over the span, so a
    /// longer one costs each pass more. A Feb 29 series is read from
    /// `leapDay(onOrAfter:timeZone:)` too.
    public static func readRange(now: Date, timeZone: TimeZone) -> (start: Date, end: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 366, to: start) ?? start.addingTimeInterval(366 * 86_400)
        return (start, end)
    }

    /// The first Feb 29 that starts at or after `start`, as one day in
    /// `timeZone`. RRULE expansion skips Feb 29 in a common year, so a read
    /// span with no Feb 29 misses a leap-day series; a one-day read of this
    /// day finds it and expands only that day's events.
    public static func leapDay(onOrAfter start: Date, timeZone: TimeZone) -> (start: Date, end: Date)? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: start)
        // A leap year comes at most 8 years apart (2096 to 2104).
        for candidate in year...(year + 8) {
            guard let day = calendar.date(from: DateComponents(year: candidate, month: 2, day: 29)),
                  calendar.component(.day, from: day) == 29, day >= start,
                  let next = calendar.date(byAdding: .day, value: 1, to: day)
            else { continue }
            return (day, next)
        }
        return nil
    }
}

/// Read-only seam over the device calendars. Production wires
/// `EKCalendarSource`; unit tests inject a fake, so no test raises a real
/// permission prompt.
public protocol CalendarSource: Sendable {
    func currentAuthorization() async -> CalendarAuthorizationStatus
    /// Raises the system prompt from `.notDetermined`; otherwise returns the
    /// decision iOS already holds.
    func requestAccess() async throws -> CalendarAuthorizationStatus
    /// Birthday series with an occurrence in `start..<end` or on the first
    /// Feb 29 at or after `start`. Needs `.fullAccess`.
    func fetchBirthdays(from start: Date, to end: Date) async throws -> [CalendarBirthday]
}

/// Default `CalendarSource` backed by one `EKEventStore`.
///
/// `@unchecked Sendable` invariant: our code touches `store` only inside
/// `lock`: the reads in `readBirthdays` and the call that starts
/// `requestAccess`. `EKEventStore.authorizationStatus(for:)` is a class
/// method and reads no instance. No `EKEvent` leaves `readBirthdays`.
public struct EKCalendarSource: CalendarSource, @unchecked Sendable {
    private let store: EKEventStore
    private let lock = NSLock()

    public init(store: EKEventStore = EKEventStore()) {
        self.store = store
    }

    public func currentAuthorization() async -> CalendarAuthorizationStatus {
        Self.translate(EKEventStore.authorizationStatus(for: .event))
    }

    /// The request starts inside `lock` on a GCD queue, so a cooperative
    /// thread never waits on a read that holds the lock (R25). The lock covers
    /// only the call that starts the request; the wait for the prompt is
    /// outside it.
    public func requestAccess() async throws -> CalendarAuthorizationStatus {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                lock.withLock {
                    store.requestFullAccessToEvents { _, error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
            }
        }
        return Self.translate(EKEventStore.authorizationStatus(for: .event))
    }

    /// `events(matching:)` blocks while it expands recurrences, so it runs
    /// off the cooperative pool, as the Contacts enumeration does (R25).
    public func fetchBirthdays(from start: Date, to end: Date) async throws -> [CalendarBirthday] {
        try await runOffCooperativePool { [self] in
            readBirthdays(from: start, to: end)
        }
    }

    /// Every event in a birthday calendar, plus all-day events with a yearly
    /// rule in any other calendar. A title or identifier match in
    /// `OccasionStore` decides which of them belong to a contact. The next
    /// Feb 29 is read on its own when the span lacks it; the caller's span
    /// starts at a day start in the device zone, so that day is read there.
    private func readBirthdays(from start: Date, to end: Date) -> [CalendarBirthday] {
        lock.withLock {
            var events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            if let leap = CalendarBirthday.leapDay(onOrAfter: start, timeZone: .current), leap.start >= end {
                events += store.events(matching: store.predicateForEvents(
                    withStart: leap.start, end: leap.end, calendars: nil))
            }
            var occurrences: [SeriesOccurrence] = []
            var series: [String: (contactIdentifier: String?, title: String)] = [:]
            for event in events {
                let inBirthdayCalendar = event.calendar?.type == .birthday
                let isYearly = event.isAllDay && (event.recurrenceRules ?? []).contains { $0.frequency == .yearly }
                guard inBirthdayCalendar || isYearly, let eventStart = event.startDate else { continue }
                let identifier = event.calendarItemIdentifier
                occurrences.append(SeriesOccurrence(
                    identifier: identifier, start: eventStart, timeZone: event.timeZone ?? .current))
                if series[identifier] == nil {
                    series[identifier] = (event.birthdayContactIdentifier, event.title ?? "")
                }
            }
            return Self.seriesMonthDays(occurrences)
                .sorted { $0.key < $1.key }
                .compactMap { identifier, monthDay in
                    series[identifier].map {
                        CalendarBirthday(contactIdentifier: $0.contactIdentifier, title: $0.title, monthDay: monthDay)
                    }
                }
        }
    }

    /// One occurrence of a calendar series, as plain values.
    struct SeriesOccurrence: Sendable {
        let identifier: String
        let start: Date
        let timeZone: TimeZone
    }

    /// The month-day of each series: 02-29 when any occurrence falls on Feb 29,
    /// else the month-day of its first occurrence. A yearly Feb 29 series shows
    /// on Feb 28 or Mar 1, or not at all, in a common year, so its first
    /// occurrence alone can give the wrong day (§9: Feb 29 fires Feb 28).
    static func seriesMonthDays(_ occurrences: [SeriesOccurrence]) -> [String: MonthDay] {
        let leapDay = MonthDay(month: 2, day: 29)
        var result: [String: MonthDay] = [:]
        for occurrence in occurrences.sorted(by: { $0.start < $1.start }) {
            guard let monthDay = monthDay(ofAllDayStart: occurrence.start, timeZone: occurrence.timeZone)
            else { continue }
            if monthDay == leapDay || result[occurrence.identifier] == nil {
                result[occurrence.identifier] = monthDay
            }
        }
        return result
    }

    /// The month-day an event starts on, read in a Gregorian calendar in the
    /// event's zone. An all-day start is midnight there, also on a DST day.
    static func monthDay(ofAllDayStart start: Date, timeZone: TimeZone) -> MonthDay? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: start)
        guard let month = parts.month, let day = parts.day else { return nil }
        return MonthDay.make(month: month, day: day)
    }

    /// `.fullAccess` shares its raw value with the iOS 16 `.authorized`, so
    /// both read as full access without naming the deprecated case.
    static func translate(_ status: EKAuthorizationStatus) -> CalendarAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted:    return .restricted
        case .denied:        return .denied
        case .fullAccess:    return .fullAccess
        case .writeOnly:     return .writeOnly
        @unknown default:    return .denied
        }
    }
}
