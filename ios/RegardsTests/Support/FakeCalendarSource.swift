import Foundation
@testable import Regards

/// A `CalendarSource` whose status and birthdays a test sets. It never raises
/// a system prompt. `fetchGate`, when set, holds the next fetch open after it
/// has taken its snapshot of the birthdays, so a test can land a newer read
/// first. `setFetchFails(true)` makes every fetch throw; `failNextFetch()`
/// makes only the next one throw. `holdNextRequest(on:)` holds the next
/// request open, after it is counted, until the gate opens. A request from
/// `.notDetermined` follows `requestOutcome`: grant (full access), deny, or
/// throw and leave the status undecided.
actor FakeCalendarSource: CalendarSource {
    struct FetchFailed: Error {}
    struct RequestFailed: Error {}

    enum RequestOutcome: Sendable {
        case grant
        case deny
        case fail
    }

    private var status: CalendarAuthorizationStatus
    private var birthdays: [CalendarBirthday]
    private var fetchFails = false
    private var failsNext = false
    private var requestOutcome: RequestOutcome
    private var fetchGate: AsyncGate?
    private var requestGate: AsyncGate?
    private(set) var fetchCount = 0
    private(set) var requestCount = 0
    private(set) var lastRange: (start: Date, end: Date)?

    init(
        status: CalendarAuthorizationStatus = .fullAccess,
        birthdays: [CalendarBirthday] = [],
        requestOutcome: RequestOutcome = .grant
    ) {
        self.status = status
        self.birthdays = birthdays
        self.requestOutcome = requestOutcome
    }

    func currentAuthorization() async -> CalendarAuthorizationStatus { status }

    func requestAccess() async throws -> CalendarAuthorizationStatus {
        requestCount += 1
        if let gate = requestGate {
            requestGate = nil
            await gate.wait()
        }
        guard status == .notDetermined else { return status }
        switch requestOutcome {
        case .grant: status = .fullAccess
        case .deny: status = .denied
        case .fail: throw RequestFailed()
        }
        return status
    }

    func fetchBirthdays(from start: Date, to end: Date) async throws -> [CalendarBirthday] {
        fetchCount += 1
        lastRange = (start, end)
        let snapshot = birthdays
        let fails = fetchFails || failsNext
        failsNext = false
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
    func failNextFetch() { failsNext = true }
    func holdNextFetch(on gate: AsyncGate) { fetchGate = gate }
    func holdNextRequest(on gate: AsyncGate) { requestGate = gate }
}
