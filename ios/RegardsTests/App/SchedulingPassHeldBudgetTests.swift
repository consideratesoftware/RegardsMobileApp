import Foundation
import Testing
@testable import Regards

/// The 60-request budget while Contacts is unknown (§9a, R66). A held occasion row takes a slot only while its
/// request is pending with the OS, so a failed read never cancels a cadence request to make room for a held
/// row that has no request. 40 tracked contacts have a birthday: 5 in June, which get a request, and 35 in
/// November and December, past the nearest 60. Each cadence contact gets its own daily 18:00 slot from
/// 2026-06-10. New York local times (`PassFixture`).
struct SchedulingPassHeldBudgetTests {
    typealias Unknown = SchedulingPassUnknownSourceTests
    typealias Entry = SchedulingPassGroupOccasionTests.Entry

    /// Contacts 1-5 have birthdays on 06-20 to 06-24, away from their own cadence days (06-10 to 06-14).
    /// Contacts 6-40 have birthdays in November and December.
    static let birthdays: [Entry] = (1...40).map { number in
        let monthDay = switch number {
        case 1...5: MonthDay(month: 6, day: 19 + number)
        case 6...30: MonthDay(month: 11, day: number - 5)
        default: MonthDay(month: 12, day: number - 30)
        }
        return Entry(number: number, monthDay: monthDay)
    }

    /// `cadenceCount` tracked contacts, contact n due 2026-06-10 10:00 plus n - 1 days, so its slot is that
    /// day at 18:00. The first 40 have the birthdays above.
    static func fixture(
        backend: RepositoryContractBackend, contacts: Unknown.ContactsCache, cadenceCount: Int
    ) async throws -> PassFixture {
        let fixture = try await Unknown.fixture(
            backend: backend, now: "2026-06-10 10:00", contacts: contacts, entries: birthdays)
        for number in 1...cadenceCount {
            try await fixture.repositories.contacts.upsert(Contact(
                id: try contractUUID(7_000 + number), systemContactRef: "pass-\(number)",
                displayName: "Pass \(number)", tracked: true, cadenceDays: 7,
                lastInteractedAt: PassFixture.at("2026-06-03 10:00").addingTimeInterval(Double(number - 1) * 86_400),
                createdAt: PassFixture.at("2026-01-01 10:00")))
        }
        return fixture
    }

    static func birthdayIds() throws -> Set<String> {
        Set(try (1...40).map { "contact-\(try contractUUID(7_000 + $0).uuidString)-birthday" })
    }

    static func byId(_ requests: [ReminderNotificationRequest]) -> [String: ReminderNotificationRequest] {
        Dictionary(requests.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// 55 cadence requests and the 5 June birthdays fill the 60. Contacts reads as unknown for one run, which
    /// holds all 40 birthday rows, and only 5 of them have a request. Nothing is cancelled or added, and the
    /// next good read leaves the same 60 with no second birthday request. Fails on old code: every held row
    /// cost a slot, so the budget fell to 20 and the sync cancelled 35 cadence requests.
    @Test(
        "An unknown Contacts read cancels no cadence request for held rows with no request",
        arguments: RepositoryContractBackend.allCases
    )
    func unknownContactsKeepsEveryCadenceRequest(backend: RepositoryContractBackend) async throws {
        let contacts = Unknown.ContactsCache()
        let fixture = try await Self.fixture(backend: backend, contacts: contacts, cadenceCount: 55)
        try await fixture.pass.runFull()
        let scheduler = try fixture.scheduler()
        let before = Self.byId(await scheduler.pendingRequests())
        let heldWithRequests = try Self.birthdayIds().filter { before[$0] != nil }
        #expect(before.count == 60)
        #expect(heldWithRequests.count >= 5 && heldWithRequests.count < 40)
        let cancelsBefore = await scheduler.cancelCalls.count
        let schedulesBefore = await scheduler.scheduleCalls.count

        await contacts.setKnown(false)
        try await fixture.pass.runFull()

        #expect(Self.byId(await scheduler.pendingRequests()) == before)
        #expect(await scheduler.cancelCalls.count == cancelsBefore)
        #expect(await scheduler.scheduleCalls.count == schedulesBefore)

        await contacts.setKnown(true)
        try await fixture.pass.runFull()

        #expect(Self.byId(await scheduler.pendingRequests()) == before)
        #expect(await scheduler.cancelCalls.count == cancelsBefore)
        for identifier in heldWithRequests {
            #expect(try await fixture.scheduleCalls(identifier).count == 1)
        }
    }

    /// 60 cadence contacts, so the nearest 60 are the 5 June birthdays and the nearest 55 cadence requests.
    /// While Contacts is unknown a new contact comes due sooner. The sync adds it and cancels only the
    /// farthest cadence request, and every held birthday request stays. The next good read keeps that set
    /// with no second birthday request. Fails on old code: the budget fell to 20 and the sync cancelled 35
    /// cadence requests.
    @Test(
        "An unknown Contacts read over the budget keeps the nearest cadence and every held request",
        arguments: RepositoryContractBackend.allCases
    )
    func unknownContactsOverTheBudgetKeepsTheNearest(backend: RepositoryContractBackend) async throws {
        let contacts = Unknown.ContactsCache()
        let fixture = try await Self.fixture(backend: backend, contacts: contacts, cadenceCount: 60)
        try await fixture.pass.runFull()
        let scheduler = try fixture.scheduler()
        let before = await scheduler.pendingRequests()
        let birthdayIds = try Self.birthdayIds()
        let held = Self.byId(before.filter { birthdayIds.contains($0.identifier) })
        #expect(before.count == 60)
        #expect(held.count >= 5 && held.count < 40)
        let farthest = try #require(before
            .filter { !birthdayIds.contains($0.identifier) }
            .max { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) })

        await contacts.setKnown(false)
        let sooner = try await fixture.addContact(61, override: PassFixture.eveningWindow(start: 12, end: 13))
        try await fixture.pass.runFull()

        let during = Self.byId(await scheduler.pendingRequests())
        #expect(during.count == 60)
        #expect(during[PassFixture.requestId(sooner)]?.fireDate == PassFixture.at("2026-06-10 12:00"))
        #expect(await scheduler.cancelCalls.last == [farthest.identifier])
        for (identifier, request) in held {
            #expect(during[identifier] == request)
        }

        await contacts.setKnown(true)
        let cancelsBefore = await scheduler.cancelCalls.count
        try await fixture.pass.runFull()

        #expect(Self.byId(await scheduler.pendingRequests()) == during)
        #expect(await scheduler.cancelCalls.count == cancelsBefore)
        for identifier in held.keys {
            #expect(try await fixture.scheduleCalls(identifier).count == 1)
        }
    }
}
