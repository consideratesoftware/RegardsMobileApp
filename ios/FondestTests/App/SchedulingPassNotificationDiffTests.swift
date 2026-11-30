import Foundation
import Testing
@testable import Fondest

/// The notification diff (TF-07e slice 4, §9 contract 5, §9a): digests, moves, cancels, the 60-request
/// cap, and the user promises Snooze, Caught up and Log other keep on the OS side. GRDB unless a test
/// says otherwise, because the mock seed cast can share a slot. Dates are New York local times
/// (`PassFixture`), window every day 18:00-19:00, so an overdue contact's slot is 2026-06-10 18:00.
struct SchedulingPassNotificationDiffTests {
    static let slot = PassFixture.at("2026-06-10 18:00")
    static let digestId = "digest-\(Int(slot.timeIntervalSince1970))"

    /// §13 idempotence: a second run on the same clock makes no writes and no OS calls.
    @Test("A second runFull makes no notification calls", arguments: RepositoryContractBackend.allCases)
    func runFullTwiceMakesNoNotificationCalls(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try SchedulingPassOccasionTests.birthdays(for: [3]), scheduling: true)
        _ = try await fixture.addContact(1)
        _ = try await fixture.addContact(2)
        _ = try await fixture.addContact(3, cadenceDays: 30, lastInteracted: "2026-06-01 10:00")
        let fake = try fixture.scheduler()
        try await fixture.pass.runFull()
        #expect(await !fake.scheduleCalls.isEmpty)
        let (writes, schedules, cancels) = (
            await fixture.reminders.writeCount, await fake.scheduleCalls.count, await fake.cancelCalls.count)

        try await fixture.pass.runFull()

        #expect(await fixture.reminders.writeCount == writes)
        #expect(await fake.scheduleCalls.count == schedules)
        #expect(await fake.cancelCalls.count == cancels)
    }

    @Test("3 overdue contacts in one slot get one digest")
    func threeOverdueInOneSlotGetOneDigest() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        for number in 1...3 { _ = try await fixture.addContact(number) }

        try await fixture.pass.runFull()

        let pending = try await fixture.scheduler().pendingRequests()
        #expect(pending == [ReminderNotificationRequest(
            identifier: Self.digestId, title: "", body: "Pass 1, Pass 2, and Pass 3 are overdue.",
            fireDate: Self.slot, kind: .digest)])
    }

    @Test("A slot with one contact gets that contact's request")
    func singleContactSlotGetsAContactRequest() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let contact = try await fixture.addContact(1)

        try await fixture.pass.runFull()

        #expect(try await fixture.scheduler().pendingRequests() == [ReminderNotificationRequest(
            identifier: PassFixture.requestId(contact), title: "", body: "Time to catch up with Pass 1.",
            fireDate: Self.slot, kind: .cadence(contactId: contact.id))])
    }

    /// Snooze persists on the OS side: before `snooze` returns, the digest naming B is gone, A has its own
    /// request at the slot, and B's request waits for the snooze slot a week on.
    @Test("A digest dissolves when one member snoozes")
    func digestDissolvesWhenAMemberSnoozes() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let first = try await fixture.addContact(1)
        let second = try await fixture.addContact(2)
        try await fixture.pass.runFull()
        #expect(try await fixture.scheduler().pendingRequests().map(\.identifier) == [Self.digestId])

        #expect(try await fixture.pass.snooze(contactId: second.id))

        let pending = try await fixture.scheduler().pendingRequests()
        #expect(pending.map(\.identifier) == [PassFixture.requestId(first), PassFixture.requestId(second)])
        #expect(pending.map(\.fireDate) == [Self.slot, PassFixture.at("2026-06-17 18:00")])
        #expect(try await fixture.scheduler().cancelCalls.contains { $0.contains(Self.digestId) })
    }

    static let interactions: [SchedulingPass.Interaction] = [.caughtUp, .other(.sms)]

    /// Caught up and Log other persist: the request moves to the next cycle under the same id, and nothing
    /// stays at the old slot.
    @Test("An interaction moves the request to the next cycle", arguments: interactions)
    func interactionMovesTheRequestToTheNextCycle(interaction: SchedulingPass.Interaction) async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()

        #expect(try await fixture.pass.recordInteraction(contactId: contact.id, interaction))

        let row = try #require(try await fixture.cadenceRow(contact))
        #expect(row.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        let pending = try await fixture.scheduler().pendingRequests()
        #expect(pending.map(\.identifier) == [PassFixture.requestId(contact)])
        #expect(pending.map(\.fireDate) == [row.scheduledFor])
    }

    /// A window edit moves the slot. The old request is cancelled first, then the new one is added under
    /// the same id, so a refused add (no permission) leaves nothing at the old time.
    @Test("A moved slot replaces the request under the same id")
    func movedSlotReplacesTheRequestUnderTheSameId() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let contact = try await fixture.addContact(1)
        let id = PassFixture.requestId(contact)
        try await fixture.pass.runFull()
        try await fixture.repositories.window.saveGlobal(PassFixture.eveningWindow(start: 20, end: 21))

        try await fixture.pass.runFull()

        #expect(try await fixture.scheduler().cancelCalls == [[id]])
        #expect(try await fixture.pendingRequest(id)?.fireDate == PassFixture.at("2026-06-10 20:00"))
    }

    enum StaleChange: String, CaseIterable, Sendable {
        case windowEdit
        case snooze
        case caughtUp
    }

    /// Amendment 1: while iOS refuses adds (permission revoked), a change must still remove the request at
    /// the old time. Otherwise a regrant in iOS Settings brings back a request outside the new window,
    /// during the snooze, or for a cycle already caught up.
    @Test("A change while adds are refused leaves no request at the old slot", arguments: StaleChange.allCases)
    func refusedAddLeavesNoStaleRequest(change: StaleChange) async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        #expect(try await fixture.pendingRequest(PassFixture.requestId(contact))?.fireDate == Self.slot)
        try await fixture.scheduler().setScheduleFails(true)

        switch change {
        case .windowEdit:
            try await fixture.repositories.window.saveGlobal(PassFixture.eveningWindow(start: 20, end: 21))
            try await fixture.pass.runFull()
        case .snooze:
            #expect(try await fixture.pass.snooze(contactId: contact.id))
        case .caughtUp:
            #expect(try await fixture.pass.recordInteraction(contactId: contact.id, .caughtUp))
        }

        #expect(try await fixture.scheduler().pendingRequests().allSatisfy { $0.fireDate != Self.slot })
    }

    @Test("An untracked contact's request is cancelled")
    func orphanRequestIsCancelled() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        var contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        contact.tracked = false
        try await fixture.repositories.contacts.upsert(contact)

        try await fixture.pass.runFull()

        #expect(try await fixture.scheduler().cancelCalls == [[PassFixture.requestId(contact)]])
        #expect(try await fixture.scheduler().pendingRequests().isEmpty)
    }

    /// The window promise: a window with no capacity gets no notification at all.
    @Test("A zero-capacity window cancels the request")
    func zeroCapacityCancelsTheRequest() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        try await fixture.repositories.window.saveGlobal(
            PassFixture.eveningWindow(quiet: TimeRange(start: TimeOfDay(hour: 17), end: TimeOfDay(hour: 20))))

        try await fixture.pass.runFull()

        #expect(try await fixture.scheduler().cancelCalls == [[PassFixture.requestId(contact)]])
        #expect(try await fixture.scheduler().pendingRequests().isEmpty)
        #expect(await fixture.pass.zeroCapacityContactIds == [contact.id])
    }

    enum NeverNotifyingDay: String, CaseIterable, Sendable {
        case futureDay
        case earlierToday
    }

    /// §9 contract 4: quiet hours 08:00 to 07:00 the next day swallow the whole occasion day. The row
    /// stays and nothing is scheduled or delivered, today or on a later day.
    @Test("An occasion that never notifies gets no request", arguments: NeverNotifyingDay.allCases)
    func neverNotifyingOccasionGetsNoRequest(day: NeverNotifyingDay) async throws {
        let override = ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 7), end: TimeOfDay(hour: 8))],
            quietHours: TimeRange(start: TimeOfDay(hour: 8), end: TimeOfDay(hour: 7)),
            timezoneIdentifier: PassFixture.zone)
        let monthDay = day == .futureDay ? MonthDay(month: 6, day: 12) : MonthDay(month: 6, day: 10)
        let fixture = try await PassFixture(
            backend: .grdb, occasions: try SchedulingPassOccasionTests.birthdays(on: monthDay, for: [1]),
            scheduling: true)
        let contact = try await fixture.addContact(1, cadenceDays: nil, override: override)

        try await fixture.pass.runFull()

        #expect(try await fixture.row(SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)) != nil)
        #expect(try await fixture.scheduler().scheduleCalls.isEmpty)
        #expect(try await fixture.scheduler().delivered.isEmpty)
    }

    @Test("Occasions at the same time never join a digest")
    func occasionsNeverJoinADigest() async throws {
        let fixture = try await PassFixture(
            backend: .grdb, occasions: try SchedulingPassOccasionTests.birthdays(for: [1, 2]), scheduling: true)
        let first = try await fixture.addContact(1, cadenceDays: nil)
        let second = try await fixture.addContact(2, cadenceDays: nil)

        try await fixture.pass.runFull()

        let pending = try await fixture.scheduler().pendingRequests()
        #expect(pending.map(\.kind) == [.occasion(contactId: first.id), .occasion(contactId: second.id)])
        #expect(pending.allSatisfy { $0.fireDate == PassFixture.at("2026-06-12 09:00") })
    }

    /// 61 contacts on 61 daily slots: the nearest 60 are pending. A 62nd contact due sooner pushes the old
    /// 60th out, and its request is cancelled.
    @Test("The request cap keeps the nearest 60")
    func requestCapKeepsTheNearest60() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        for index in 0...60 {
            try await fixture.repositories.contacts.upsert(Contact(
                id: try contractUUID(7_001 + index), systemContactRef: "pass-\(index + 1)",
                displayName: "Pass \(index + 1)", tracked: true, cadenceDays: 7,
                lastInteractedAt: PassFixture.at("2026-06-03 10:00").addingTimeInterval(Double(index) * 86_400),
                createdAt: PassFixture.at("2026-01-01 10:00")))
        }
        try await fixture.pass.runFull()
        let pending = try await fixture.scheduler().pendingRequests()
        #expect(pending.count == 60)
        let farthest = "contact-\(try contractUUID(7_061).uuidString)-cadence"
        let sixtieth = "contact-\(try contractUUID(7_060).uuidString)-cadence"
        #expect(!pending.contains { $0.identifier == farthest })
        #expect(pending.contains { $0.identifier == sixtieth })

        let sooner = try await fixture.addContact(62, override: PassFixture.eveningWindow(start: 12, end: 13))
        try await fixture.pass.runFull()

        let after = try await fixture.scheduler().pendingRequests()
        #expect(after.count == 60)
        #expect(after.contains { $0.identifier == PassFixture.requestId(sooner) })
        #expect(!after.contains { $0.identifier == sixtieth })
        #expect(try await fixture.scheduler().cancelCalls.last == [sixtieth])
    }

    /// A digest spans contacts, so `run(for: A)` plans across all of them and keeps B's share unchanged.
    @Test("A run for one contact keeps the other contacts' requests")
    func runForOneContactKeepsOtherRequests() async throws {
        let fixture = try await PassFixture(backend: .grdb, scheduling: true)
        let first = try await fixture.addContact(1)
        _ = try await fixture.addContact(2)
        try await fixture.pass.runFull()
        let fake = try fixture.scheduler()
        let (schedules, cancels) = (await fake.scheduleCalls.count, await fake.cancelCalls.count)

        try await fixture.pass.run(for: first.id)

        #expect(await fake.scheduleCalls.count == schedules)
        #expect(await fake.cancelCalls.count == cancels)
        #expect(await fake.pendingRequests().map(\.identifier) == [Self.digestId])
    }

    /// §13 DST: on the America/Los_Angeles fall-back day the 01:00 slot start is one instant, and the
    /// request fires at exactly the row's instant (the adapter pins the trigger to UTC).
    @Test("A fall-back day slot's request fires at the row's instant")
    func fallBackSlotRequestUsesTheRowInstant() async throws {
        let fixture = try await PassFixture(
            backend: .grdb, now: "2026-10-31 15:00",
            window: PassFixture.eveningWindow(start: 1, end: 2, zone: "America/Los_Angeles"), scheduling: true)
        let contact = try await fixture.addContact(1, lastInteracted: "2026-10-20 10:00")

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.cadenceRow(contact))
        let candidates = [
            EngineFixtures.date("2026-11-01T01:00:00-07:00"), EngineFixtures.date("2026-11-01T01:00:00-08:00"),
        ]
        #expect(candidates.contains(row.scheduledFor))
        #expect(try await fixture.pendingRequest(PassFixture.requestId(contact))?.fireDate == row.scheduledFor)
    }

    /// Privacy: visible text holds display names only, never an id.
    @Test("Request content never carries an identifier")
    func requestContentNeverCarriesAnIdentifier() async throws {
        let fixture = try await PassFixture(
            backend: .grdb, now: "2026-06-10 18:30",
            occasions: { contacts in
                contacts.flatMap { contact in [
                    ContactOccasion(contactId: contact.id, kind: .birthday, monthDay: MonthDay(month: 6, day: 12)),
                    ContactOccasion(
                        contactId: contact.id, kind: .customOccasion, monthDay: MonthDay(month: 6, day: 14)),
                ] }
            },
            scheduling: true)
        var contacts: [Contact] = []
        for number in 1...3 { contacts.append(try await fixture.addContact(number)) }
        contacts.append(try await fixture.addContact(4, override: PassFixture.eveningWindow(start: 20, end: 21)))

        try await fixture.pass.runFull()

        let fake = try fixture.scheduler()
        let requests = await fake.scheduleCalls + fake.delivered
        #expect(Set(requests.map(\.category)) == Set(NotificationCategory.allCases))
        for request in requests {
            let text = request.title + request.body
            #expect(!text.contains("contact-") && !text.contains("digest-"))
            #expect(contacts.allSatisfy { !text.contains($0.id.uuidString) })
        }
    }
}
