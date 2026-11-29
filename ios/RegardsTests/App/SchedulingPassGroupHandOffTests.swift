import Foundation
import Testing
@testable import Regards

/// Occasion hand-offs the TF-12 review left untested (§7 "Scheduling under virtual merges", §9a): a reconcile
/// that archives and unarchives the card that owns a group's birthday, a run while Calendar has no known
/// result, and a card with 2 dates of one kind. Dates are New York local times (`PassFixture`); occasions fire
/// at 09:00. No test touches a real calendar.
struct SchedulingPassGroupHandOffTests {
    typealias Group = SchedulingPassGroupOccasionTests

    /// Calendar as a cache: known and answering, or unknown and empty, as on a failed read.
    actor CalendarCache {
        private(set) var known = true
        func setKnown(_ value: Bool) { known = value }
    }

    static func fixture(
        backend: RepositoryContractBackend, now: String, calendar: CalendarCache, entries: [Group.Entry]
    ) async throws -> PassFixture {
        let source = try Group.source(entries)
        return try await PassFixture(
            backend: backend, now: now,
            occasions: { cards in
                let read = await source(cards)
                return await calendar.known ? read : read.filter { $0.source != .calendar }
            },
            unknownOccasionSources: { await calendar.known ? [] : [.calendar] }, scheduling: true)
    }

    /// Every birthday row and request time of the fixture, so a test can show a date never appeared.
    static func birthdayTimes(_ fixture: PassFixture) async throws -> [Date] {
        let rows = try await fixture.repositories.reminders.fetchSchedule().reminders.filter { $0.kind == .birthday }
        let requests = try await fixture.scheduler().scheduleCalls.filter { $0.identifier.hasSuffix("-birthday") }
        return rows.map(\.scheduledFor) + requests.map(\.fireDate)
    }

    /// The face owns 08-01 and the member has the same date. Archiving the face on 08-01 hands the group to the
    /// member, and unarchiving it hands it back; neither notifies the birthday again.
    @Test(
        "Archiving and unarchiving the birthday owner keeps one reminder",
        arguments: RepositoryContractBackend.allCases
    )
    func archivingAndUnarchivingTheBirthdayOwnerKeepsOneReminder(backend: RepositoryContractBackend) async throws {
        let august1 = MonthDay(month: 8, day: 1)
        let fixture = try await PassFixture(
            backend: backend, now: "2026-07-20 10:00",
            occasions: try Group.source([Entry(number: 1, monthDay: august1), Entry(number: 2, monthDay: august1)]),
            scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(face, with: [member])
        fixture.setNow("2026-08-01 09:30")
        try await fixture.pass.runFull()
        let delivered = [PassFixture.requestId(face, .birthday)]
        #expect(try await Group.birthdayDeliveries(fixture, face, member) == delivered)
        let fired = PassFixture.at("2026-08-01 09:00")

        fixture.setNow("2026-08-01 10:00")
        try await fixture.archive(face)

        let handed = try #require(
            try await fixture.row(SchedulingPass.reminderID(contactId: member.id, kind: .birthday)))
        #expect(handed.state == .fired)
        #expect(handed.scheduledFor == fired)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(member, .birthday)) == nil)

        fixture.setNow("2026-08-01 11:00")
        let before = try await fixture.repositories.reminders.fetchSchedule()
        var returning = try #require(try await fixture.repositories.contacts.fetch(id: face.id))
        returning.archivedAt = nil
        try await fixture.repositories.contacts.upsert(returning)
        try await fixture.pass.carryCycles(since: before)
        try await fixture.pass.runFull()

        let back = try #require(try await fixture.row(SchedulingPass.reminderID(contactId: face.id, kind: .birthday)))
        #expect(back.state == .fired)
        #expect(back.scheduledFor == fired)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(face, .birthday)) == nil)

        fixture.setNow("2026-08-02 10:00")
        try await fixture.pass.runFull()

        let pending = try await fixture.repositories.reminders.fetchAllPending().filter {
            $0.kind == .birthday && ($0.contactId == face.id || $0.contactId == member.id)
        }
        #expect(pending.map(\.scheduledFor) == [PassFixture.at("2027-08-01 09:00")])
        #expect(try await Group.birthdayDeliveries(fixture, face, member) == delivered)
    }

    /// The face has no birthday; card 3, created first, has a Calendar 08-01, and card 2 has none. A run while
    /// Calendar is unknown holds the face's row and request (no Contacts birthday in the family), and the next
    /// good run changes nothing.
    @Test(
        "A Calendar-unknown run keeps the earliest member's Calendar birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func calendarUnknownRunKeepsTheEarliestMembersCalendarBirthday(backend: RepositoryContractBackend) async throws {
        let calendar = CalendarCache()
        let fixture = try await Self.fixture(
            backend: backend, now: "2026-07-20 10:00", calendar: calendar,
            entries: [Entry(number: 3, monthDay: MonthDay(month: 8, day: 1), source: .calendar)])
        let face = try await fixture.addContact(1)
        let second = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-03-01 10:00")
        let third = try await fixture.addContact(
            3, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-02-01 10:00")
        _ = try await fixture.mergeGroup(face, with: [second, third])
        let row = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        let request = PassFixture.requestId(face, .birthday)
        let sent = try #require(try await fixture.pendingRequest(request))

        await calendar.setKnown(false)
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) == sent)

        await calendar.setKnown(true)
        let fake = try fixture.scheduler()
        let counts = (await fixture.reminders.writeCount, await fake.scheduleCalls.count, await fake.cancelCalls.count)
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) == sent)
        #expect(await fixture.reminders.writeCount == counts.0)
        #expect(await fake.scheduleCalls.count == counts.1)
        #expect(await fake.cancelCalls.count == counts.2)
    }

    /// Card 3, created first, has a Contacts 08-01, and card 2 a Calendar 07-25. The Contacts date wins the
    /// family, so a Calendar-unknown run doesn't hold the birthday, and 07-25 never appears.
    @Test(
        "A Calendar-unknown run still uses the earliest member's Contacts birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func calendarUnknownRunStillUsesTheEarliestMembersContactsBirthday(
        backend: RepositoryContractBackend
    ) async throws {
        let entries = [
            Entry(number: 3, monthDay: MonthDay(month: 8, day: 1)),
            Entry(number: 2, monthDay: MonthDay(month: 7, day: 25), source: .calendar),
        ]
        let calendar = CalendarCache()
        let fixture = try await Self.fixture(
            backend: backend, now: "2026-07-20 10:00", calendar: calendar, entries: entries)
        let face = try await fixture.addContact(1)
        let second = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-03-01 10:00")
        let third = try await fixture.addContact(
            3, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-02-01 10:00")
        _ = try await fixture.mergeGroup(face, with: [second, third])
        let row = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-08-01 09:00"))

        await calendar.setKnown(false)
        let read = try await Group.source(entries)([face, second, third]).filter { $0.source != .calendar }
        let held = SchedulingPass.heldOccasionKinds(
            of: [face], from: read, grouping: try await fixture.pass.currentGrouping(), unknown: [.calendar])
        #expect(held[face.id] == nil)
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, .birthday) == row)
        await calendar.setKnown(true)
        try await fixture.pass.runFull()
        #expect(try await fixture.occasionRow(face, .birthday) == row)
        let july25 = PassFixture.at("2026-07-25 09:00")
        #expect(try await Self.birthdayTimes(fixture).allSatisfy { $0 != july25 })
    }

    /// Pins the §7 wording: a card's 2 anniversaries are 2 real dates, reminded in turn with one row of the
    /// kind at a time, nearest first, and nothing a third time.
    @Test("A card with 2 anniversaries is reminded of each in turn", arguments: RepositoryContractBackend.allCases)
    func cardWithTwoAnniversariesIsRemindedOfEachInTurn(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1, kind: .anniversary, monthDay: MonthDay(month: 6, day: 10)),
            Entry(number: 1, kind: .anniversary, monthDay: MonthDay(month: 6, day: 20)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-01 10:00", occasions: try Group.source(entries), scheduling: true)
        let contact = try await fixture.addContact(1)
        let request = PassFixture.requestId(contact, .anniversary)
        func pendingAnniversaries() async throws -> [Date] {
            try await fixture.repositories.reminders.fetchPending(forContact: contact.id)
                .filter { $0.kind == .anniversary }.map(\.scheduledFor)
        }
        func deliveries() async throws -> Int {
            try await fixture.scheduler().delivered.filter { $0.identifier == request }.count
        }

        try await fixture.pass.runFull()
        #expect(try await pendingAnniversaries() == [PassFixture.at("2026-06-10 09:00")])

        fixture.setNow("2026-06-10 09:30")
        try await fixture.pass.runFull()
        #expect(try await deliveries() == 1)
        fixture.setNow("2026-06-11 10:00")
        try await fixture.pass.runFull()
        #expect(try await pendingAnniversaries() == [PassFixture.at("2026-06-20 09:00")])

        fixture.setNow("2026-06-20 09:30")
        try await fixture.pass.runFull()
        #expect(try await deliveries() == 2)
        fixture.setNow("2026-06-21 10:00")
        try await fixture.pass.runFull()
        #expect(try await pendingAnniversaries() == [PassFixture.at("2027-06-10 09:00")])

        fixture.setNow("2026-12-31 10:00")
        try await fixture.pass.runFull()
        #expect(try await deliveries() == 2)
    }

    typealias Entry = Group.Entry
}
