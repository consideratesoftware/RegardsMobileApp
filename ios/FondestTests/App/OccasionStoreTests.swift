import Foundation
import Testing
@testable import Fondest

/// The Contacts and Calendar occasion cache (TF-12, §9 "Annual recurrence",
/// §9a). Fakes only: no test reads the device stores or raises a prompt.
struct OccasionStoreTests {
    static let june12 = MonthDay(month: 6, day: 12)
    static let june20 = MonthDay(month: 6, day: 20)

    static func person(
        _ ref: String,
        _ given: String = "Leia",
        _ family: String = "Organa",
        birthday: MonthDay? = nil,
        dates: [ContactDate] = []
    ) -> SystemContact {
        SystemContact(
            identifier: ref, givenName: given, familyName: family, phoneNumbers: [], emailAddresses: [],
            birthday: birthday.map { DateComponents(month: $0.month, day: $0.day) }, dates: dates)
    }

    static func card(_ number: Int, _ ref: String, group: UUID? = nil, archived: Bool = false) throws -> Contact {
        Contact(
            id: try contractUUID(8_000 + number), systemContactRef: ref, displayName: "Card \(number)",
            contactGroupId: group, archivedAt: archived ? Date(timeIntervalSince1970: 1_700_000_000) : nil)
    }

    static func calendarBirthday(
        _ title: String, _ monthDay: MonthDay = june20, id: String? = nil
    ) -> CalendarBirthday {
        CalendarBirthday(contactIdentifier: id, title: title, monthDay: monthDay)
    }

    static func store(_ contacts: MutableContactsSource, _ calendar: FakeCalendarSource?) -> OccasionStore {
        OccasionStore(contacts: contacts, calendar: calendar, clock: { Date(timeIntervalSince1970: 1_781_000_000) })
    }

    /// A store after its first load, as the pass reads it.
    static func loadedStore(_ contacts: MutableContactsSource, _ calendar: FakeCalendarSource?) async -> OccasionStore {
        let store = store(contacts, calendar)
        await store.loadIfNeeded()
        return store
    }

    // MARK: - Precedence and matching

    @Test("A Contacts birthday wins over a Calendar birthday for the same card")
    func contactsBirthdayWinsOverACalendarBirthday() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a", birthday: Self.june12)])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday")])
        let card = try Self.card(1, "a")

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [card])

        #expect(found == [ContactOccasion(contactId: card.id, kind: .birthday, monthDay: Self.june12)])
    }

    @Test("A Calendar birthday fills a card that has none in Contacts, with its other dates kept")
    func calendarBirthdayFillsAContactWithNone() async throws {
        let anniversary = ContactDate(kind: .anniversary, monthDay: MonthDay(month: 3, day: 4))
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a", dates: [anniversary])])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday")])
        let card = try Self.card(1, "a")

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [card])

        #expect(found == [
            ContactOccasion(contactId: card.id, kind: .anniversary, monthDay: MonthDay(month: 3, day: 4)),
            ContactOccasion(contactId: card.id, kind: .birthday, monthDay: Self.june20, source: .calendar),
        ])
    }

    /// The event names its Contacts card, so the title doesn't matter.
    @Test("A Calendar event matches by its Contacts identifier")
    func calendarEventMatchesByContactIdentifier() async throws {
        let contacts = MutableContactsSource(status: .denied)
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Mom", id: "a")])
        let card = try Self.card(1, "a")
        let other = try Self.card(2, "b")

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [card, other])

        #expect(found == [
            ContactOccasion(contactId: card.id, kind: .birthday, monthDay: Self.june20, source: .calendar),
        ])
    }

    @Test("A Calendar title matches one Contacts display name, ignoring case, accents and a curly apostrophe")
    func calendarTitleMatchesOneDisplayName() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [
            Self.person("a", "Padmé", "Amidala"), Self.person("b", "Leia", "Organa"),
        ])
        let calendar = FakeCalendarSource(birthdays: [
            Self.calendarBirthday("padme amidala\u{2019}s Birthday"),
            Self.calendarBirthday("Padmé Amidala's party", Self.june12),
        ])
        let padme = try Self.card(1, "a")
        let leia = try Self.card(2, "b")

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [padme, leia])

        #expect(found == [
            ContactOccasion(contactId: padme.id, kind: .birthday, monthDay: Self.june20, source: .calendar),
        ])
    }

    @Test("A Calendar title that matches 2 ungrouped contacts is ignored")
    func ambiguousCalendarTitleIsIgnored() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a"), Self.person("b")])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday")])
        let group = try contractUUID(8_900)

        let store = await Self.loadedStore(contacts, calendar)

        #expect(await store.occasions(for: [try Self.card(1, "a"), try Self.card(2, "b")]).isEmpty)
        // One of the 2 is archived, or only one is grouped: still ambiguous.
        #expect(await store.occasions(for: [
            try Self.card(1, "a", group: group), try Self.card(2, "b", group: group, archived: true),
        ]).isEmpty)
        #expect(await store.occasions(for: [try Self.card(1, "a", group: group), try Self.card(2, "b")]).isEmpty)
    }

    /// Amendment 3. Merged duplicates share a display name, so a Calendar-only birthday for them must still
    /// remind the face once. Under the unique-name rule alone it reminded nobody.
    @Test("A Calendar title that matches the cards of one merged group is kept, and reminds the face once")
    func calendarTitleMatchingOneMergedGroupIsKept() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [
            Self.person("pass-1"), Self.person("pass-2"),
        ])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday", Self.june12)])
        let store = Self.store(contacts, calendar)
        let fixture = try await PassFixture(
            backend: .mock, occasions: { await store.occasions(for: $0) },
            loadOccasions: { await store.loadIfNeeded() }, scheduling: true)
        let face = try await fixture.addContact(1)
        let member = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")

        let group = try await fixture.mergeGroup(face, with: [member])

        let grouped = [face, member].map { card -> Contact in
            var card = card
            card.contactGroupId = group.id
            return card
        }
        #expect(await store.occasions(for: grouped).count == 1)
        #expect(try await fixture.occasionRow(face, .birthday)?.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(try await fixture.occasionRow(member, .birthday) == nil)
        let requests = try await fixture.scheduler().pendingRequests().filter { $0.identifier.hasSuffix("-birthday") }
        #expect(requests.map(\.identifier) == [PassFixture.requestId(face, .birthday)])
    }

    @Test("A Feb 29 birthday is kept as Feb 29 from either source")
    func leapDayBirthdayIsKept() async throws {
        let leapDay = MonthDay(month: 2, day: 29)
        let contacts = MutableContactsSource(status: .authorized, contacts: [
            Self.person("a", birthday: leapDay), Self.person("b", "Han", "Solo"),
        ])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Han Solo's birthday", leapDay)])
        let leia = try Self.card(1, "a")
        let han = try Self.card(2, "b")

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [leia, han])

        #expect(found == [
            ContactOccasion(contactId: leia.id, kind: .birthday, monthDay: leapDay),
            ContactOccasion(contactId: han.id, kind: .birthday, monthDay: leapDay, source: .calendar),
        ])
    }

    // MARK: - Permission

    @Test(
        "Calendar is not read without full access",
        arguments: [CalendarAuthorizationStatus.notDetermined, .denied, .restricted, .writeOnly]
    )
    func calendarIsNotReadUnlessFullAccess(status: CalendarAuthorizationStatus) async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a")])
        let calendar = FakeCalendarSource(status: status, birthdays: [Self.calendarBirthday("Leia Organa's birthday")])

        let found = await Self.loadedStore(contacts, calendar).occasions(for: [try Self.card(1, "a")])

        #expect(found.isEmpty)
        #expect(await calendar.fetchCount == 0)
    }

    @Test("A refresh never asks for a permission")
    func refreshNeverAsksForPermission() async throws {
        let contacts = MutableContactsSource(status: .notDetermined)
        let calendar = FakeCalendarSource(status: .notDetermined)
        let store = Self.store(contacts, calendar)

        await store.refresh()
        _ = await store.occasions(for: [try Self.card(1, "a")])
        await store.refresh()

        #expect(contacts.requestCountValue() == 0)
        #expect(await calendar.requestCount == 0)
        #expect(await calendar.currentAuthorization() == .notDetermined)
    }

    @Test("Revoking Calendar access drops the Calendar occasions on the next refresh")
    func revokedCalendarDropsCalendarOccasions() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a")])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday")])
        let store = await Self.loadedStore(contacts, calendar)
        let card = try Self.card(1, "a")
        #expect(await store.occasions(for: [card]).count == 1)

        await calendar.setStatus(.denied)
        await store.refresh()

        #expect(await store.occasions(for: [card]).isEmpty)
    }

    @Test("Contacts denied gives no Contacts occasions")
    func contactsDeniedGivesNoContactsOccasions() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a", birthday: Self.june12)])
        let store = await Self.loadedStore(contacts, nil)
        let card = try Self.card(1, "a")
        #expect(await store.occasions(for: [card]).count == 1)

        contacts.setStatus(.denied)
        await store.refresh()

        #expect(await store.occasions(for: [card]).isEmpty)
        #expect(contacts.fetchCountValue() == 1)
    }

    // MARK: - Failures and ordering

    @Test("A failed read keeps that source's last occasions", arguments: ["contacts", "calendar"])
    func failedReadKeepsTheLastOccasions(failing: String) async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [
            Self.person("a", birthday: Self.june12), Self.person("b", "Han", "Solo"),
        ])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Han Solo's birthday")])
        let store = await Self.loadedStore(contacts, calendar)
        let cards = [try Self.card(1, "a"), try Self.card(2, "b")]
        let before = await store.occasions(for: cards)
        #expect(before.count == 2)

        if failing == "contacts" {
            contacts.setFetchFails(true)
            await calendar.setBirthdays([])
        } else {
            await calendar.setFetchFails(true)
            contacts.setContacts([Self.person("b", "Han", "Solo")])
        }
        await store.refresh()

        let after = await store.occasions(for: cards)
        if failing == "contacts" {
            // Contacts keeps Leia's birthday; Calendar read fine and now has none.
            #expect(after == [before[0]])
        } else {
            // Calendar keeps Han's birthday; Contacts read fine and Leia's is gone.
            #expect(after == [before[1]])
        }
    }

    /// Invariant 1: the first load reads each source once, a loaded store reads no source, and
    /// `occasions(for:)` never reads one, so the pass lock never spans a read (R66).
    @Test("The first load reads each source once, and the occasions read only the cache")
    func firstLoadReadsOnceAndOccasionsReadTheCache() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a", birthday: Self.june12)])
        let calendar = FakeCalendarSource()
        let store = Self.store(contacts, calendar)

        #expect(await store.occasions(for: [try Self.card(1, "a")]).isEmpty)
        #expect(contacts.fetchCountValue() == 0)
        await store.loadIfNeeded()
        await store.loadIfNeeded()

        #expect(await store.occasions(for: [try Self.card(1, "a")]).count == 1)
        #expect(contacts.fetchCountValue() == 1, "a loaded store reads no source")
        #expect(await calendar.fetchCount == 1)
    }

    /// Invariant 5. Refresh 1 reads the old Calendar and parks; refresh 2 reads the new one and lands;
    /// refresh 1 then finishes with its old read, which must not replace refresh 2's.
    @Test("An older refresh never overwrites a newer one")
    func olderRefreshNeverOverwritesANewerOne() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a")])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday", Self.june12)])
        let store = Self.store(contacts, calendar)
        let gate = AsyncGate()
        await calendar.holdNextFetch(on: gate)
        let older = Task { await store.refresh() }
        await gate.waitUntilArrived()

        await calendar.setBirthdays([Self.calendarBirthday("Leia Organa's birthday", Self.june20)])
        await store.refresh()
        await gate.open()
        await older.value

        let card = try Self.card(1, "a")
        #expect(await store.occasions(for: [card]) == [
            ContactOccasion(contactId: card.id, kind: .birthday, monthDay: Self.june20, source: .calendar),
        ])
    }

    /// Delete everything (TF-15). A refresh that started before the reset is an
    /// older read, so it can't fill the cache or mark a source known again.
    @Test("Reset forgets both sources, and a refresh started before it writes nothing back")
    func resetForgetsBothSourcesAndDropsAnOlderRead() async throws {
        let contacts = MutableContactsSource(status: .authorized, contacts: [Self.person("a", birthday: Self.june12)])
        let calendar = FakeCalendarSource(birthdays: [Self.calendarBirthday("Leia Organa's birthday")])
        let store = await Self.loadedStore(contacts, calendar)
        let card = try Self.card(1, "a")
        #expect(await store.occasions(for: [card]).count == 1)
        let gate = AsyncGate()
        await calendar.holdNextFetch(on: gate)
        let older = Task { await store.refresh() }
        await gate.waitUntilArrived()

        await store.reset()
        #expect(await store.unknownSources() == [.contacts, .calendar])
        await gate.open()
        await older.value

        #expect(await store.unknownSources() == [.contacts, .calendar])
        #expect(await store.occasions(for: [card]).isEmpty)
    }
}
