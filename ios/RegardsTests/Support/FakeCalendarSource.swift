import Foundation
@testable import Regards

/// A `CalendarSource` whose status and birthdays a test sets. It never raises
/// a system prompt. `fetchGate`, when set, holds the next fetch open after it
/// has taken its snapshot of the birthdays, so a test can land a newer read
/// first. `setFetchFails(true)` makes every fetch throw.
actor FakeCalendarSource: CalendarSource {
    struct FetchFailed: Error {}

    private var status: CalendarAuthorizationStatus
    private var birthdays: [CalendarBirthday]
    private var fetchFails = false
    private var fetchGate: AsyncGate?
    private(set) var fetchCount = 0
    private(set) var requestCount = 0
    private(set) var lastRange: (start: Date, end: Date)?

    init(status: CalendarAuthorizationStatus = .fullAccess, birthdays: [CalendarBirthday] = []) {
        self.status = status
        self.birthdays = birthdays
    }

    func currentAuthorization() async -> CalendarAuthorizationStatus { status }

    func requestAccess() async throws -> CalendarAuthorizationStatus {
        requestCount += 1
        if status == .notDetermined { status = .fullAccess }
        return status
    }

    func fetchBirthdays(from start: Date, to end: Date) async throws -> [CalendarBirthday] {
        fetchCount += 1
        lastRange = (start, end)
        let snapshot = birthdays
        let fails = fetchFails
        if let gate = fetchGate {
            fetchGate = nil
            await gate.wait()
        }
        if fails { throw FetchFailed() }
        return snapshot
    }

    func setStatus(_ newStatus: CalendarAuthorizationStatus) { status = newStatus }
    func setBirthdays(_ newBirthdays: [CalendarBirthday]) { birthdays = newBirthdays }
    func setFetchFails(_ fails: Bool) { fetchFails = fails }
    func holdNextFetch(on gate: AsyncGate) { fetchGate = gate }
}
