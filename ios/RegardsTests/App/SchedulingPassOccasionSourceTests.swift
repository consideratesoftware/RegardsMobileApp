import Foundation
import Testing
@testable import Regards

/// The pass over the real occasion source (TF-12, PR30): `OccasionStore` fed by
/// Contacts and Calendar fakes. Dates are New York local times (`PassFixture`);
/// occasions fire at 09:00 and cadence slots open at 18:00.
struct SchedulingPassOccasionSourceTests {
    static let june12 = MonthDay(month: 6, day: 12)

    /// Fixture contact 1 ("pass-1") as Contacts holds it.
    static func leia(birthday: MonthDay? = nil) -> SystemContact {
        OccasionStoreTests.person("pass-1", birthday: birthday)
    }

    static func calendarLeia(_ monthDay: MonthDay = june12) -> CalendarBirthday {
        CalendarBirthday(contactIdentifier: nil, title: "Leia Organa's birthday", monthDay: monthDay)
    }

    struct Harness {
        let fixture: PassFixture
        let contacts: MutableContactsSource
        let calendar: FakeCalendarSource
        let store: OccasionStore
    }

    static func harness(
        backend: RepositoryContractBackend,
        now: String = "2026-06-10 10:00",
        contacts: [SystemContact],
        calendar birthdays: [CalendarBirthday] = []
    ) async throws -> Harness {
        let contacts = MutableContactsSource(status: .authorized, contacts: contacts)
        let calendar = FakeCalendarSource(birthdays: birthdays)
        let store = OccasionStore(contacts: contacts, calendar: calendar)
        let fixture = try await PassFixture(
            backend: backend, now: now, occasions: { await store.occasions(for: $0) },
            loadOccasions: { await store.loadIfNeeded() }, scheduling: true)
        return Harness(fixture: fixture, contacts: contacts, calendar: calendar, store: store)
    }

    /// Delivered birthday requests for `contact`.
    static func birthdayDeliveries(_ fixture: PassFixture, _ contact: Contact) async throws -> Int {
        let id = PassFixture.requestId(contact, .birthday)
        return try await fixture.scheduler().delivered.filter { $0.identifier == id }.count
    }

    // MARK: - PR30 exit evidence

    /// PR30's exit test: production composition with a store, then Upcoming shows the Calendar-only birthday.
    /// Fails on old code: `makeProduction` passed no occasions.
    @MainActor
    @Test("A Calendar-only birthday appears in Upcoming", arguments: RepositoryContractBackend.allCases)
    func calendarOnlyBirthdayAppearsInUpcoming(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        try await repositories.window.saveGlobal(PassFixture.eveningWindow())
        let environment = AppEnvironment(
            contacts: repositories.contacts, groups: repositories.groups, reminders: repositories.reminders,
            interactions: repositories.interactions, window: repositories.window, profile: repositories.profile)
        let contact = Contact(
            systemContactRef: "pass-1", displayName: "Leia Organa", tracked: true, cadenceDays: 30,
            lastInteractedAt: PassFixture.at("2026-06-09 10:00"))
        try await environment.contacts.upsert(contact)
        let store = OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: [Self.leia()]),
            calendar: FakeCalendarSource(birthdays: [Self.calendarLeia()]))
        let now = PassFixture.at("2026-06-10 10:00")
        let runtime = try await AppRuntime.makeProduction(
            environment: environment, clock: { now }, occasionStore: store)

        try await runtime.scheduler.runFull()
        let upcoming = RegardsTabRoot.makeUpcomingViewModel(runtime: runtime)
        await upcoming.load()

        let rows = upcoming.groups.flatMap(\.rows).filter { $0.kind == .birthday }
        #expect(rows.map(\.occasionText) == ["Birthday"])
        #expect(rows.first?.contactId == contact.id)
        #expect(rows.first?.scheduledFor == PassFixture.at("2026-06-12 09:00"))
    }

    @Test("The same birthday from both sources gives one reminder", arguments: RepositoryContractBackend.allCases)
    func sameBirthdayFromBothSourcesGivesOneReminder(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(
            backend: backend, contacts: [Self.leia(birthday: Self.june12)],
            calendar: [CalendarBirthday(contactIdentifier: "pass-1", title: "Leia Organa", monthDay: Self.june12)])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)

        try await fixture.pass.runFull()

        let rows = try await fixture.repositories.reminders.fetchPending(forContact: contact.id)
        #expect(rows.filter { $0.kind == .birthday }.map(\.scheduledFor) == [PassFixture.at("2026-06-12 09:00")])
        #expect(try await fixture.scheduleCalls(PassFixture.requestId(contact, .birthday)).count == 1)
    }

    // MARK: - Revocation

    @Test(
        "Revoking Calendar cancels a future Calendar birthday and leaves the cadence row",
        arguments: RepositoryContractBackend.allCases
    )
    func revokingCalendarCancelsAFutureCalendarBirthday(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(backend: backend, contacts: [Self.leia()], calendar: [Self.calendarLeia()])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        let birthdayID = SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)
        #expect(try await fixture.occasionRow(contact, .birthday) != nil)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(contact, .birthday)) != nil)
        let cadence = try await fixture.cadenceRow(contact)

        await harness.calendar.setStatus(.denied)
        await harness.store.refresh()
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(contact, .birthday) == nil)
        #expect(try await fixture.row(birthdayID)?.state == .cancelled)
        #expect(try await fixture.pendingRequest(PassFixture.requestId(contact, .birthday)) == nil)
        #expect(try await fixture.cadenceRow(contact) == cadence)
    }

    @Test(
        "Revoking Calendar keeps a fired birthday as history and sends nothing",
        arguments: RepositoryContractBackend.allCases
    )
    func revokingCalendarKeepsAFiredBirthdayAndSendsNothing(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(backend: backend, contacts: [Self.leia()], calendar: [Self.calendarLeia()])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)
        let birthdayID = SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)
        try await fixture.pass.runFull()
        fixture.setNow("2026-06-12 09:30")
        try await fixture.pass.runFull()
        #expect(try await fixture.row(birthdayID)?.state == .fired)
        #expect(try await Self.birthdayDeliveries(fixture, contact) == 1)

        await harness.calendar.setStatus(.denied)
        await harness.store.refresh()
        fixture.setNow("2026-06-12 10:00")
        try await fixture.pass.runFull()

        let row = try #require(try await fixture.row(birthdayID))
        #expect(row.state == .fired)
        #expect(row.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await Self.birthdayDeliveries(fixture, contact) == 1)
    }

    // MARK: - Failed first read

    /// Holds the store a launch built, so a test can start a fresh one, as the next launch does.
    actor StoreBox {
        private var store: OccasionStore
        init(_ store: OccasionStore) { self.store = store }
        func replace(with newStore: OccasionStore) { store = newStore }
        func occasions(for cards: [Contact]) async -> [ContactOccasion] { await store.occasions(for: cards) }
        func loadIfNeeded() async { await store.loadIfNeeded() }
    }

    /// The next launch's first read throws once. The pass must not take the empty cache for "no
    /// occasions". Fails on old code: the failed refresh marked the store loaded, so the pass cancelled
    /// the row and its request.
    @Test(
        "A failed first read after launch keeps the pending birthday",
        arguments: RepositoryContractBackend.allCases, ["contacts", "calendar"]
    )
    func failedFirstReadKeepsThePendingBirthday(backend: RepositoryContractBackend, failing: String) async throws {
        let fromContacts = failing == "contacts"
        let people = [Self.leia(birthday: fromContacts ? Self.june12 : nil)]
        let birthdays = fromContacts ? [] : [Self.calendarLeia()]
        let box = StoreBox(OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people),
            calendar: FakeCalendarSource(birthdays: birthdays)))
        let fixture = try await PassFixture(
            backend: backend, occasions: { await box.occasions(for: $0) },
            loadOccasions: { await box.loadIfNeeded() }, scheduling: true)
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        let request = PassFixture.requestId(contact, .birthday)
        #expect(try await fixture.pendingRequest(request) != nil)

        let contacts = MutableContactsSource(status: .authorized, contacts: people)
        let calendar = FakeCalendarSource(birthdays: birthdays)
        if fromContacts {
            contacts.setFetchFails(true)
            // The hook runs before the fetch reads the flag, so only the first fetch throws.
            contacts.setFetchAllContactsHook { if contacts.fetchCountValue() >= 1 { contacts.setFetchFails(false) } }
        } else {
            await calendar.failNextFetch()
        }
        let relaunched = OccasionStore(contacts: contacts, calendar: calendar)
        await box.replace(with: relaunched)
        await relaunched.refresh()
        try await fixture.pass.runFull()

        #expect(try await fixture.occasionRow(contact, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) != nil)
    }

    // MARK: - R66

    /// R66. Once the first read has landed, a refresh held on its Calendar read never holds Caught up or
    /// Snooze, which read the cache. Fails under the mutation where `occasions(for:)` awaits the in-flight
    /// refresh: both calls then wait on the closed gate and the bounded wait times out.
    @Test("A slow occasion read does not block Caught up or Snooze", arguments: RepositoryContractBackend.allCases)
    func slowOccasionReadDoesNotBlockCaughtUpOrSnooze(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(backend: backend, contacts: [Self.leia()], calendar: [Self.calendarLeia()])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)
        await harness.store.refresh()
        try await fixture.pass.runFull()
        let gate = AsyncGate()
        await harness.calendar.holdNextFetch(on: gate)
        let slowRefresh = Task { await harness.store.refresh() }
        await gate.waitUntilArrived()

        let done = AsyncGate()
        let actions = Task {
            _ = try await fixture.pass.recordInteraction(contactId: contact.id, .caughtUp)
            let snoozed = try await fixture.pass.snooze(contactId: contact.id)
            await done.open()
            return snoozed
        }
        var finished = false
        for _ in 0..<300 where !finished {
            try await Task.sleep(for: .milliseconds(10))
            finished = await done.isOpened
        }

        #expect(finished, "Caught up and Snooze waited on the Calendar read")
        await gate.open()
        await slowRefresh.value
        _ = try await actions.value
    }

    /// R66 on a cold start. The relaunched store has never loaded and its Calendar read is held. A Caught
    /// up or a regroup is the first caller: it waits for the read outside the pass lock, so another pass
    /// entry (the cycle carry) runs to completion meanwhile, and the pending birthday is kept once the read
    /// lands. Fails on old code: `occasions(for:)` ran the first read inside the lock, so the carry waited
    /// on the gate. Fails under the mutation where `lockAfterLoadingOccasions()` skips `loadOccasions()`:
    /// the pass reads the empty cache and cancels the birthday row and its request.
    @Test(
        "A cold-start Caught up or regroup reads occasions outside the pass lock",
        arguments: RepositoryContractBackend.allCases, ["caughtUp", "regroup"]
    )
    func coldStartEntryReadsOccasionsOutsideTheLock(backend: RepositoryContractBackend, entry: String) async throws {
        let people = [Self.leia()]
        let box = StoreBox(OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people),
            calendar: FakeCalendarSource(birthdays: [Self.calendarLeia()])))
        let fixture = try await PassFixture(
            backend: backend, occasions: { await box.occasions(for: $0) },
            loadOccasions: { await box.loadIfNeeded() }, scheduling: true)
        let contact = try await fixture.addContact(1)
        // The first launch loads as the coordinator does, before its pass.
        await box.loadIfNeeded()
        try await fixture.pass.runFull()
        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        let request = PassFixture.requestId(contact, .birthday)
        #expect(try await fixture.pendingRequest(request) != nil)

        let calendar = FakeCalendarSource(birthdays: [Self.calendarLeia()])
        let gate = AsyncGate()
        await calendar.holdNextFetch(on: gate)
        await box.replace(with: OccasionStore(
            contacts: MutableContactsSource(status: .authorized, contacts: people), calendar: calendar))
        let first = Task {
            if entry == "caughtUp" {
                _ = try await fixture.pass.recordInteraction(contactId: contact.id, .caughtUp)
            } else {
                try await fixture.pass.regroup {}
            }
        }
        // Bounded, so the mutation that never reads fails on the row check below instead of hanging.
        var arrived = false
        for _ in 0..<500 where !arrived {
            arrived = await gate.arrivalCount > 0
            if !arrived { try await Task.sleep(for: .milliseconds(10)) }
        }

        let before = try await fixture.repositories.reminders.fetchSchedule()
        let done = AsyncGate()
        let other = Task {
            try await fixture.pass.carryCycles(since: before)
            await done.open()
        }
        var finished = false
        for _ in 0..<500 where !finished {
            try await Task.sleep(for: .milliseconds(10))
            finished = await done.isOpened
        }

        #expect(finished, "the pass lock was held across the Calendar read")
        await gate.open()
        try await first.value
        try await other.value
        #expect(try await fixture.occasionRow(contact, .birthday) == row)
        #expect(try await fixture.pendingRequest(request) != nil)
    }

    // MARK: - Year rollover

    @Test("On Dec 31 a Jan 1 birthday is next January", arguments: RepositoryContractBackend.allCases)
    func yearRolloverBirthdayIsNextJanuary(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(
            backend: backend, now: "2026-12-31 10:00", contacts: [Self.leia(birthday: MonthDay(month: 1, day: 1))])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2027-01-01 09:00"))
        #expect(row.state == .pending)
    }

    @Test(
        "A Dec 31 birthday after its time fires once, then rolls over to next year",
        arguments: RepositoryContractBackend.allCases
    )
    func newYearsEveBirthdayAfterItsTimeFiresOnceThenRollsOver(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.harness(
            backend: backend, now: "2026-12-31 10:00", contacts: [Self.leia(birthday: MonthDay(month: 12, day: 31))])
        let fixture = harness.fixture
        let contact = try await fixture.addContact(1)

        try await fixture.pass.runFull()
        try await fixture.pass.runFull()
        #expect(try await Self.birthdayDeliveries(fixture, contact) == 1)

        fixture.setNow("2027-01-01 10:00")
        try await fixture.pass.runFull()

        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2027-12-31 09:00"))
        #expect(try await Self.birthdayDeliveries(fixture, contact) == 1)
    }
}
