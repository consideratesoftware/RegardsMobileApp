import Foundation
import Testing
@testable import Fondest

/// Occasions under virtual merges (TF-12, §7 "Scheduling under virtual merges", §9a): the face is reminded of
/// one date per kind from its family's active cards under its own id, an absorbed card gets none, and the
/// occasion carry keeps a merge or unmerge from notifying an occurrence that already fired. Dates are New York
/// local times (`PassFixture`); occasions fire at 09:00 and cadence slots open at 18:00.
struct SchedulingPassGroupOccasionTests {
    static let june12 = MonthDay(month: 6, day: 12)

    /// One occasion as the source reads it, by fixture contact number.
    struct Entry: Sendable {
        let number: Int
        var kind: ReminderKind = .birthday
        var monthDay: MonthDay = SchedulingPassGroupOccasionTests.june12
        var source: OccasionSource = .contacts
    }

    /// A source that answers only for the cards the pass asks about, as the real one does.
    static func source(_ entries: [Entry]) throws -> @Sendable ([Contact]) async -> [ContactOccasion] {
        let table = try entries.map { (id: try contractUUID(7_000 + $0.number), entry: $0) }
        return { cards in
            let asked = Set(cards.map(\.id))
            return table.filter { asked.contains($0.id) }.map {
                ContactOccasion(
                    contactId: $0.id, kind: $0.entry.kind, monthDay: $0.entry.monthDay, source: $0.entry.source
                )
            }
        }
    }

    /// Delivered birthday requests that name `contacts`, in order.
    static func birthdayDeliveries(_ fixture: PassFixture, _ contacts: Contact...) async throws -> [String] {
        let ids = Set(contacts.map { PassFixture.requestId($0, .birthday) })
        return try await fixture.scheduler().delivered.map(\.identifier).filter { ids.contains($0) }
    }

    // MARK: - The face gets the group's occasions

    /// Fails on old code: each card kept its own birthday row, so the group got 2 rows and 2 requests.
    @Test(
        "Group cards that share a birthday get one reminder under the face",
        arguments: RepositoryContractBackend.allCases
    )
    func groupCardsSharingABirthdayGetOneReminderUnderTheFace(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try Self.source([Entry(number: 1), Entry(number: 2)]), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")

        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await fixture.occasionRow(member, .birthday) == nil)
        #expect(try await fixture.scheduleCalls(PassFixture.requestId(face, .birthday)).count == 1)
        #expect(try await fixture.scheduleCalls(PassFixture.requestId(member, .birthday)).isEmpty)
        fixture.setNow("2026-06-12 09:30")
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == [PassFixture.requestId(face, .birthday)])
    }

    /// Fails on old code: the untracked member is no target, and the face had no birthday of its own.
    @Test(
        "A group birthday from an untracked member reminds the face",
        arguments: RepositoryContractBackend.allCases
    )
    func groupBirthdayFromAnUntrackedMemberRemindsTheFace(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try Self.source([Entry(number: 2)]), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)

        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await fixture.pendingRequest(PassFixture.requestId(face, .birthday)) != nil)
    }

    /// Fails on old code: the absorbed card kept its own pending birthday row.
    @Test(
        "An absorbed card's pending occasion row is cancelled on merge",
        arguments: RepositoryContractBackend.allCases
    )
    func absorbedCardsPendingOccasionRowIsCancelledOnMerge(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try Self.source([Entry(number: 2)]), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        let pending = try #require(try await fixture.occasionRow(member, .birthday))

        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.occasionRow(member, .birthday) == nil)
        let cancel = TransitionCall(id: pending.id, from: .pending, to: .cancelled, applied: true)
        #expect(await fixture.reminders.transitionLog.contains(cancel))
        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == pending.scheduledFor)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(member, .birthday)) == nil)
        #expect(try await Self.birthdayDeliveries(fixture, face, member).isEmpty)
    }

    /// Amendment 2: a member's Calendar birthday never beats the face's Contacts one. Fails without the
    /// per-family precedence: the nearest date, the member's 06-20, wins, and the next year fires both dates.
    @Test(
        "A face's Contacts birthday wins over a member's Calendar birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func faceContactsBirthdayWinsOverAMembersCalendarBirthday(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1),
            Entry(number: 2, monthDay: MonthDay(month: 6, day: 20), source: .calendar),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-15 10:00", occasions: try Self.source(entries))
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)

        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2027-06-12 09:00"))
        let birthdays = try await fixture.repositories.reminders.fetchSchedule().reminders
            .filter { $0.kind == .birthday && ($0.contactId == face.id || $0.contactId == member.id) }
        #expect(birthdays.allSatisfy { $0.scheduledFor != PassFixture.at("2026-06-20 09:00") })
    }

    /// Fails on old code: on 12-31 the nearest family date, the member's 2027-01-05, became the face's row and
    /// the group was reminded of a second birthday 6 days after the first.
    @Test("A group keeps the face's birthday across a year rollover", arguments: RepositoryContractBackend.allCases)
    func groupKeepsTheFacesBirthdayAcrossAYearRollover(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1, monthDay: MonthDay(month: 12, day: 30)),
            Entry(number: 2, monthDay: MonthDay(month: 1, day: 5)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-12-20 10:00", occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [member])
        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-12-30 09:00"))
        let delivered = [PassFixture.requestId(face, .birthday)]
        fixture.setNow("2026-12-30 09:30")
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)

        fixture.setNow("2026-12-31 10:00")
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2027-12-30 09:00"))
        let january5 = PassFixture.at("2027-01-05 09:00")
        let birthdays = try await fixture.repositories.reminders.fetchSchedule().reminders
            .filter { $0.kind == .birthday && ($0.contactId == face.id || $0.contactId == member.id) }
        #expect(birthdays.allSatisfy { $0.scheduledFor != january5 })
        let requests = try await fixture.scheduleCalls(PassFixture.requestId(face, .birthday))
            + fixture.scheduleCalls(PassFixture.requestId(member, .birthday))
        #expect(requests.allSatisfy { $0.fireDate != january5 })
        fixture.setNow("2027-01-05 09:30")
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
    }

    /// The face has no birthday, so the earliest-created member (ties by id) gives it, even when another member's date
    /// is nearer. Fails on old code: the row landed on 06-20, the nearer date, then moved to 08-01 on 06-21.
    @Test(
        "A group with no face birthday takes the first member's date, whichever is nearer",
        arguments: RepositoryContractBackend.allCases
    )
    func groupWithNoFaceBirthdayTakesTheFirstMembersDateWhicheverIsNearer(
        backend: RepositoryContractBackend
    ) async throws {
        let entries = [
            Entry(number: 2, monthDay: MonthDay(month: 8, day: 1)),
            Entry(number: 3, monthDay: MonthDay(month: 6, day: 20)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-15 10:00", occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let second = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        let third = try await fixture.addContact(3, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [second, third])
        let row = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        let birthdays = try await fixture.repositories.reminders.fetchSchedule().reminders
            .filter { $0.kind == .birthday }
        #expect(birthdays.allSatisfy { $0.scheduledFor != PassFixture.at("2026-06-20 09:00") })
        let faceRequest = PassFixture.requestId(face, .birthday)
        #expect(try await fixture.scheduleCalls(faceRequest).count == 1)

        fixture.setNow("2026-06-21 10:00")
        try await fixture.pass.runFull()

        let after = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(after.id == row.id)
        #expect(after.scheduledFor == row.scheduledFor)
        #expect(try await fixture.scheduleCalls(faceRequest).count == 1)
    }

    /// Pin. Custom occasions are separate events, so a member's custom date takes its turn once the face's
    /// passes. This passed before this pull request too, since the face then had every family date. It pins
    /// the custom-occasion exemption from the owner filter: without the exemption, the member's 09-15 is
    /// dropped and the row moves to the face's 2027-05-01.
    @Test("A member's custom occasion is reminded after the face's", arguments: RepositoryContractBackend.allCases)
    func membersCustomOccasionIsRemindedAfterTheFaces(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1, kind: .customOccasion, monthDay: MonthDay(month: 5, day: 1)),
            Entry(number: 2, kind: .customOccasion, monthDay: MonthDay(month: 9, day: 15)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-04-20 10:00", occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [member])
        let custom = ReminderKind.customOccasion
        #expect(try await fixture.occasionRow(face, custom)?.scheduledFor == PassFixture.at("2026-05-01 09:00"))

        fixture.setNow("2026-05-02 10:00")
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, custom)?.scheduledFor == PassFixture.at("2026-09-15 09:00"))
        #expect(try await fixture.occasionRow(member, custom) == nil)
    }

    /// Unmerge hands each card its own date back. Fails on old code at the merged check: the face took the
    /// nearest family date, the member's 06-20. The unmerge half is a pin of the stand-alone path, which the
    /// owner rule leaves alone.
    @Test("An unmerge gives each card its own birthday back", arguments: RepositoryContractBackend.allCases)
    func unmergeGivesEachCardItsOwnBirthdayBack(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1, monthDay: MonthDay(month: 8, day: 1)),
            Entry(number: 2, monthDay: MonthDay(month: 6, day: 20)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-15 10:00", occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        let group = try await fixture.mergeGroup(face, with: [member])
        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        #expect(try await fixture.occasionRow(member, .birthday) == nil)

        try await fixture.unmergeGroup(group)

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        #expect(try await fixture.occasionRow(member, .birthday)?.scheduledFor == PassFixture.at("2026-06-20 09:00"))
    }

    /// Fails on old code: Snooze read the member's unused 06-17 date and skipped the face's own slot that day.
    /// The face's birthday is 12-30, so the snoozed slot stays on 06-17 at 18:00.
    @Test("Snooze ignores a member's birthday the group doesn't use", arguments: RepositoryContractBackend.allCases)
    func snoozeIgnoresAMembersBirthdayTheGroupDoesNotUse(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1, monthDay: MonthDay(month: 12, day: 30)),
            Entry(number: 2, monthDay: MonthDay(month: 6, day: 17)),
        ]
        let fixture = try await PassFixture(backend: backend, occasions: try Self.source(entries))
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.pass.snooze(contactId: face.id))

        let moved = try #require(try await fixture.cadenceRow(face))
        #expect(moved.snoozedUntil == PassFixture.at("2026-06-17 10:00"))
        #expect(moved.scheduledFor == PassFixture.at("2026-06-17 18:00"))
    }

    // MARK: - The occasion carry

    /// The member's birthday fired at 09:00; the merge at 10:00 hands it to the face, which has none of its own.
    /// Fails without the occasion carry: the face's birthday is "today, fire now" and is delivered at 10:00.
    @Test("A merge on a birthday that fired doesn't notify again", arguments: RepositoryContractBackend.allCases)
    func mergeOnABirthdayThatFiredDoesNotNotifyAgain(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-12 08:00", occasions: try Self.source([Entry(number: 2)]),
            scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        fixture.setNow("2026-06-12 09:30")
        try await fixture.pass.runFull()
        let delivered = [PassFixture.requestId(member, .birthday)]
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
        fixture.setNow("2026-06-12 10:00")

        _ = try await fixture.mergeGroup(face, with: [member])

        let carried = try #require(
            try await fixture.row(SchedulingPass.reminderID(contactId: face.id, kind: .birthday)))
        #expect(carried.state == .fired)
        #expect(carried.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
        fixture.setNow("2026-06-12 12:00")
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
    }

    /// Both cards have a 06-12 birthday, reminded once under the face at 09:00. The unmerge at 10:00 gives the
    /// member its own row again. Fails without the occasion carry: the member is delivered at 10:00.
    @Test(
        "An unmerge on a birthday that fired doesn't notify the other card",
        arguments: RepositoryContractBackend.allCases
    )
    func unmergeOnABirthdayThatFiredDoesNotNotifyTheOtherCard(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try Self.source([Entry(number: 1), Entry(number: 2)]), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        let group = try await fixture.mergeGroup(face, with: [member])
        fixture.setNow("2026-06-12 09:30")
        try await fixture.pass.runFull()
        let delivered = [PassFixture.requestId(face, .birthday)]
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
        fixture.setNow("2026-06-12 10:00")

        try await fixture.unmergeGroup(group)

        let carried = try #require(
            try await fixture.row(SchedulingPass.reminderID(contactId: member.id, kind: .birthday)))
        #expect(carried.state == .fired)
        #expect(carried.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, member) == delivered)
    }

    // MARK: - Idempotence and contract 6

    @Test(
        "A second runFull with group occasions makes no writes or OS calls",
        arguments: RepositoryContractBackend.allCases
    )
    func runFullTwiceIsNoOpWithGroupOccasions(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 1),
            Entry(number: 2, kind: .anniversary, monthDay: MonthDay(month: 7, day: 1)),
            Entry(number: 3, monthDay: MonthDay(month: 6, day: 14), source: .calendar),
            Entry(number: 3, kind: .customOccasion, monthDay: MonthDay(month: 6, day: 20)),
        ]
        let fixture = try await PassFixture(backend: backend, occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        let untracked = try await fixture.addContact(3, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [member, untracked])
        try await fixture.pass.runFull()
        let fake = try fixture.scheduler()
        let counts = (await fixture.reminders.writeCount, await fake.scheduleCalls.count, await fake.cancelCalls.count)

        try await fixture.pass.runFull()

        #expect(await fixture.reminders.writeCount == counts.0)
        #expect(await fake.scheduleCalls.count == counts.1)
        #expect(await fake.cancelCalls.count == counts.2)
        let pending = try await fixture.repositories.reminders.fetchPending(forContact: face.id)
        #expect(Set(pending.map(\.kind)) == [.cadence, .birthday, .anniversary, .customOccasion])
    }

    /// Contract 6 with the occasion on a member. Snoozed on 06-10, the floor is 06-17 10:00 and its slot
    /// 06-17 18:00, the member's birthday. Fails on old code: Snooze read only the face's occasions.
    @Test("Snooze moves past a group member's birthday", arguments: RepositoryContractBackend.allCases)
    func snoozeMovesPastAGroupMembersBirthday(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, occasions: try Self.source([Entry(number: 2, monthDay: MonthDay(month: 6, day: 17))]))
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [member])

        #expect(try await fixture.pass.snooze(contactId: face.id))

        let moved = try #require(try await fixture.cadenceRow(face))
        #expect(moved.snoozedUntil == PassFixture.at("2026-06-17 10:00"))
        #expect(moved.scheduledFor == PassFixture.at("2026-06-18 18:00"))
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes, "the next run keeps the deferred slot")
    }
}

// In an extension to keep the struct body under `type_body_length`.
extension SchedulingPassGroupOccasionTests {
    /// A rename that reorders the members by name keeps the same card's birthday. Fails on old code: the face
    /// took the nearest family date, so once 08-01 fired the group was reminded of 08-02 the next day. Fails
    /// too under a display-name owner order: renaming "Pass 3" to "Al" on 08-01 hands the group 08-02.
    @Test("Renaming a member keeps the group's birthday", arguments: RepositoryContractBackend.allCases)
    func renamingAMemberKeepsTheGroupsBirthday(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 2, monthDay: MonthDay(month: 8, day: 1)),
            Entry(number: 3, monthDay: MonthDay(month: 8, day: 2)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-07-20 10:00", occasions: try Self.source(entries), scheduling: true)
        let face = try await fixture.addContact(1)
        let second = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: nil, tracked: false)
        let third = try await fixture.addContact(3, cadenceDays: nil, lastInteracted: nil, tracked: false)
        _ = try await fixture.mergeGroup(face, with: [second, third])
        fixture.setNow("2026-08-01 09:30")
        try await fixture.pass.runFull()
        let delivered = [PassFixture.requestId(face, .birthday)]
        #expect(try await Self.birthdayDeliveries(fixture, face, second, third) == delivered)

        var renamed = try #require(try await fixture.repositories.contacts.fetch(id: third.id))
        renamed.displayName = "Al"
        try await fixture.repositories.contacts.upsert(renamed)
        fixture.setNow("2026-08-01 10:00")
        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(SchedulingPass.reminderID(contactId: face.id, kind: .birthday)))
        #expect(row.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        #expect(try await fixture.pendingRequest(PassFixture.requestId(face, .birthday)) == nil)
        fixture.setNow("2026-08-02 09:30")
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, face, second, third) == delivered)
    }

    /// The face has no birthday, and card 3 was created before card 2, so card 3's 08-01 gives the group's
    /// birthday though card 2 sorts first by id and its 06-20 is nearer. Fails with the createdAt tier removed
    /// from the owner order: card 2 owns the kind by id and the row lands on 06-20.
    @Test(
        "A group with no face birthday takes the earliest-created member's date",
        arguments: RepositoryContractBackend.allCases
    )
    func groupWithNoFaceBirthdayTakesTheEarliestCreatedMembersDate(backend: RepositoryContractBackend) async throws {
        let entries = [
            Entry(number: 2, monthDay: MonthDay(month: 6, day: 20)),
            Entry(number: 3, monthDay: MonthDay(month: 8, day: 1)),
        ]
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-15 10:00", occasions: try Self.source(entries))
        let face = try await fixture.addContact(1)
        let second = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-03-01 10:00")
        let third = try await fixture.addContact(
            3, cadenceDays: nil, lastInteracted: nil, tracked: false, createdAt: "2026-02-01 10:00")

        _ = try await fixture.mergeGroup(face, with: [second, third])

        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-08-01 09:00"))
        let birthdays = try await fixture.repositories.reminders.fetchSchedule().reminders
            .filter { $0.kind == .birthday }
        #expect(birthdays.allSatisfy { $0.scheduledFor != PassFixture.at("2026-06-20 09:00") })
    }
}

extension SchedulingPassOccasionTests {
    /// §9 "Notification fired": a due pending occasion row is marked fired with only its state changed, so its
    /// `scheduledFor` becomes the fire time the hold reads. A pin of the marking step for occasion rows.
    @Test(
        "A pending occasion row that comes due is marked fired and keeps its time",
        arguments: RepositoryContractBackend.allCases
    )
    func pendingOccasionRowThatComesDueIsMarkedFiredAndKeepsItsTime(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-12 08:00", occasions: try Self.birthdays(for: [1]))
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        let pending = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(pending.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        fixture.setNow("2026-06-12 09:30")

        try await fixture.pass.runFull()

        var expected = pending
        expected.state = .fired
        #expect(try await fixture.row(pending.id) == expected)
        let log = await fixture.reminders.transitionLog.filter { $0.id == pending.id }
        #expect(log == [TransitionCall(id: pending.id, from: .pending, to: .fired, applied: true)])
    }
}
