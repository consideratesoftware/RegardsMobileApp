import Foundation
import Testing
@testable import Regards

/// A source with no good read this launch is unknown (`OccasionStore.unknownSources()`), and the pass leaves
/// the occasion rows and OS requests that source could have written alone (`heldOccasionKinds`). A source
/// without permission is known and empty, so its rows are cancelled. Dates are New York local times
/// (`PassFixture`); occasions fire at 09:00 and cadence slots open at 18:00.
struct SchedulingPassUnknownSourceTests {
    typealias Source = SchedulingPassOccasionSourceTests
    typealias Group = SchedulingPassGroupOccasionTests

    /// Holds the store a launch built, so a test can start a fresh one, as the next launch does.
    actor Box {
        private var store: OccasionStore
        init(_ store: OccasionStore) { self.store = store }
        func replace(with newStore: OccasionStore) { store = newStore }
        func occasions(for cards: [Contact]) async -> [ContactOccasion] { await store.occasions(for: cards) }
        func loadIfNeeded() async { await store.loadIfNeeded() }
        func unknownSources() async -> Set<OccasionSource> { await store.unknownSources() }
    }

    static func fixture(backend: RepositoryContractBackend, box: Box) async throws -> PassFixture {
        try await PassFixture(
            backend: backend, occasions: { await box.occasions(for: $0) },
            loadOccasions: { await box.loadIfNeeded() }, unknownOccasionSources: { await box.unknownSources() },
            scheduling: true)
    }

    /// Contacts as a cache over `entries`: known and answering, or unknown and empty, as on a failed read.
    actor ContactsCache {
        private(set) var known = true
        func setKnown(_ value: Bool) { known = value }
    }

    static func fixture(
        backend: RepositoryContractBackend, now: String, contacts: ContactsCache, entries: [Group.Entry]
    ) async throws -> PassFixture {
        let source = try Group.source(entries)
        return try await PassFixture(
            backend: backend, now: now, occasions: { await contacts.known ? await source($0) : [] },
            unknownOccasionSources: { await contacts.known ? [] : [.contacts] }, scheduling: true)
    }

    static func han(birthday: MonthDay) -> SystemContact {
        OccasionStoreTests.person("pass-2", "Han", "Solo", birthday: birthday)
    }

    // MARK: - The store

    @Test("A source is unknown until a good read, and known when its permission is off")
    func storeNamesUnknownSources() async {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Source.leia()])
        let calendar = FakeCalendarSource(status: .denied)
        let store = OccasionStore(contacts: contacts, calendar: calendar)
        #expect(await store.unknownSources() == [.contacts, .calendar])

        contacts.setFetchFails(true)
        await store.refresh()
        #expect(await store.unknownSources() == [.contacts])

        contacts.setFetchFails(false)
        await store.refresh()
        #expect(await store.unknownSources().isEmpty)
    }

    // MARK: - Contacts unknown

    /// The next launch's Contacts read throws on the Caught up's own load. The Contacts birthday row and its
    /// request stay as they were, and the cadence row still moves to the new cycle. Once a read lands, the
    /// next pass keeps the same row and adds no second request. Fails on old code and under the mutation
    /// where `heldOccasionKinds` returns `[:]`: the pass read Contacts as empty and cancelled the row.
    @Test(
        "A Contacts read that throws on a Caught up's own load keeps the birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func failedContactsReadKeepsTheBirthday(backend: RepositoryContractBackend) async throws {
        let people = [Source.leia(birthday: Source.june12)]
        let box = Box(OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people),
            calendar: FakeCalendarSource()))
        let fixture = try await Self.fixture(backend: backend, box: box)
        let contact = try await fixture.addContact(1)
        await box.loadIfNeeded()
        try await fixture.pass.runFull()
        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        let request = PassFixture.requestId(contact, .birthday)
        let sent = try #require(try await fixture.pendingRequest(request))

        let contacts = MutableContactsSource(status: .authorized, contacts: people)
        contacts.setFetchFails(true)
        await box.replace(with: OccasionStore(contacts: contacts, calendar: FakeCalendarSource()))
        #expect(try await fixture.pass.recordInteraction(contactId: contact.id, .caughtUp))

        #expect(contacts.fetchCountValue() == 1)
        #expect(try await fixture.occasionRow(contact, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) == sent)
        let cadence = try #require(try await fixture.cadenceRow(contact))
        #expect(cadence.scheduledFor == PassFixture.at("2026-06-17 18:00"))
        #expect(try await fixture.pendingRequest(PassFixture.requestId(contact))?.fireDate == cadence.scheduledFor)

        contacts.setFetchFails(false)
        try await fixture.pass.runFull()

        let pending = try await fixture.repositories.reminders.fetchPending(forContact: contact.id)
        #expect(pending.filter { $0.kind == .birthday } == [row])
        #expect(try await fixture.pendingRequest(request) == sent)
        #expect(try await fixture.scheduleCalls(request).count == 1)
        #expect(try await fixture.cadenceRow(contact) == cadence)
    }

    /// The member's birthday fired at 09:00, and the merge at 10:00 runs while Contacts is unknown. The face's
    /// own birthday row (06-14) and its request stay; the carry moves only its `firedCycle`. Once Contacts is
    /// known, the next run keeps that row and sends no second birthday. Fails on old code: the carry wrote
    /// the face's row fired at 06-12 09:00, and the sync cancelled the 06-14 request.
    @Test(
        "A merge while Contacts is unknown keeps the face's pending birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func mergeWhileContactsIsUnknownKeepsTheBirthday(backend: RepositoryContractBackend) async throws {
        let contacts = ContactsCache()
        let fixture = try await Self.fixture(
            backend: backend, now: "2026-06-12 08:00", contacts: contacts,
            entries: [.init(number: 1, monthDay: MonthDay(month: 6, day: 14)), .init(number: 2)])
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        try await fixture.pass.runFull()
        fixture.setNow("2026-06-12 09:30")
        try await fixture.pass.runFull()
        let fired = PassFixture.requestId(member, .birthday)
        #expect(try await Group.birthdayDeliveries(fixture, face, member) == [fired])
        let row = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-06-14 09:00"))
        let request = PassFixture.requestId(face, .birthday)
        let sent = try #require(try await fixture.pendingRequest(request))

        await contacts.setKnown(false)
        fixture.setNow("2026-06-12 10:00")
        _ = try await fixture.mergeGroup(face, with: [member])

        let kept = try #require(try await fixture.occasionRow(face, .birthday))
        #expect(kept.scheduledFor == row.scheduledFor)
        #expect(kept.firedCycle == PassFixture.at("2026-06-12 09:00"))
        #expect(try await fixture.pendingRequest(request) == sent)

        await contacts.setKnown(true)
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(face, .birthday) == kept)
        #expect(try await fixture.pendingRequest(request) == sent)
        #expect(try await fixture.scheduleCalls(request).count == 1)
        #expect(try await Group.birthdayDeliveries(fixture, face, member) == [fired])
    }

    /// Contacts is unknown when the user snoozes on 06-10, and the held birthday row fires on 06-17, the floor's
    /// day. Snooze moves the slot past it to 06-18, as the run does, so the next run rewrites nothing and the
    /// birthday keeps its request. Fails on old code: Snooze read no held day and put the slot on 06-17 18:00,
    /// the birthday's day, and the next run moved it to 06-18.
    @Test(
        "Snooze while Contacts is unknown moves past the held birthday's day",
        arguments: RepositoryContractBackend.allCases
    )
    func snoozeWhileContactsIsUnknownMovesPastTheHeldBirthday(backend: RepositoryContractBackend) async throws {
        let contacts = ContactsCache()
        let fixture = try await Self.fixture(
            backend: backend, now: "2026-06-10 10:00", contacts: contacts,
            entries: [.init(number: 1, monthDay: MonthDay(month: 6, day: 17))])
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        let birthday = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(birthday.scheduledFor == PassFixture.at("2026-06-17 09:00"))
        let request = PassFixture.requestId(contact, .birthday)
        let sent = try #require(try await fixture.pendingRequest(request))

        await contacts.setKnown(false)
        #expect(try await fixture.pass.snooze(contactId: contact.id))

        let snoozed = try #require(try await fixture.cadenceRow(contact))
        #expect(snoozed.scheduledFor == PassFixture.at("2026-06-18 18:00"))
        try await fixture.pass.runFull()
        #expect(try await fixture.cadenceRow(contact) == snoozed)
        #expect(try await fixture.occasionRow(contact, .birthday) == birthday)
        #expect(try await fixture.pendingRequest(request) == sent)
    }

    // MARK: - Calendar unknown

    /// The next launch's Calendar read throws on every entry until it recovers, while Contacts reads well.
    /// Contact 1's Calendar birthday row and request stay; contact 2's Contacts birthday moves to its new
    /// date. Fails on old code and under the mutation where `heldOccasionKinds` returns `[:]`: the Calendar
    /// row was cancelled.
    @Test(
        "A Calendar read that throws keeps the Calendar birthday and still reconciles Contacts",
        arguments: RepositoryContractBackend.allCases
    )
    func failedCalendarReadKeepsTheCalendarBirthday(backend: RepositoryContractBackend) async throws {
        let box = Box(OccasionStore(
            contacts: MutableContactsSource(
                status: .authorized, contacts: [Source.leia(), Self.han(birthday: MonthDay(month: 6, day: 20))]),
            calendar: FakeCalendarSource(birthdays: [Source.calendarLeia()])))
        let fixture = try await Self.fixture(backend: backend, box: box)
        let leia = try await fixture.addContact(1)
        let han = try await fixture.addContact(2)
        await box.loadIfNeeded()
        try await fixture.pass.runFull()
        let row = try #require(try await fixture.occasionRow(leia, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        let request = PassFixture.requestId(leia, .birthday)
        let sent = try #require(try await fixture.pendingRequest(request))
        #expect(try await fixture.occasionRow(han, .birthday)?.scheduledFor == PassFixture.at("2026-06-20 09:00"))

        let calendar = FakeCalendarSource(birthdays: [Source.calendarLeia()])
        await calendar.setFetchFails(true)
        await box.replace(with: OccasionStore(
            contacts: MutableContactsSource(
                status: .authorized, contacts: [Source.leia(), Self.han(birthday: MonthDay(month: 6, day: 25))]),
            calendar: calendar))
        #expect(try await fixture.pass.recordInteraction(contactId: leia.id, .caughtUp))
        try await fixture.pass.runFull()

        #expect(await calendar.fetchCount == 2)
        #expect(try await fixture.occasionRow(leia, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) == sent)
        let moved = PassFixture.at("2026-06-25 09:00")
        #expect(try await fixture.occasionRow(han, .birthday)?.scheduledFor == moved)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(han, .birthday))?.fireDate == moved)

        await calendar.setFetchFails(false)
        try await fixture.pass.runFull()

        let pending = try await fixture.repositories.reminders.fetchPending(forContact: leia.id)
        #expect(pending.filter { $0.kind == .birthday } == [row])
        #expect(try await fixture.pendingRequest(request) == sent)
        #expect(try await fixture.scheduleCalls(request).count == 1)
    }

    // MARK: - Calendar off

    /// Calendar access is off on the next launch, a known empty result, so the Calendar birthday row and
    /// its request are cancelled and the cadence row stays. Fails under the mutation where
    /// `OccasionStore.unknownSources()` names a source without permission: the row was held.
    @Test(
        "Calendar access turned off before a launch still cancels the Calendar birthday",
        arguments: RepositoryContractBackend.allCases
    )
    func calendarOffCancelsTheCalendarBirthday(backend: RepositoryContractBackend) async throws {
        let people = [Source.leia()]
        let box = Box(OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people),
            calendar: FakeCalendarSource(birthdays: [Source.calendarLeia()])))
        let fixture = try await Self.fixture(backend: backend, box: box)
        let contact = try await fixture.addContact(1)
        await box.loadIfNeeded()
        try await fixture.pass.runFull()
        let birthdayID = SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)
        #expect(try await fixture.occasionRow(contact, .birthday) != nil)
        let request = PassFixture.requestId(contact, .birthday)
        #expect(try await fixture.pendingRequest(request) != nil)
        let cadence = try await fixture.cadenceRow(contact)

        await box.replace(with: OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people),
            calendar: FakeCalendarSource(status: .denied, birthdays: [Source.calendarLeia()])))
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(contact, .birthday) == nil)
        #expect(try await fixture.row(birthdayID)?.state == .cancelled)
        #expect(try await fixture.pendingRequest(request) == nil)
        #expect(try await fixture.cadenceRow(contact) == cadence)
    }
}
