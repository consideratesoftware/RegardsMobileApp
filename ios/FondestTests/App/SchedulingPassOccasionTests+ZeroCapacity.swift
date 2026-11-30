import Foundation
import Testing
@testable import Fondest

/// Occasion rows for a contact whose window has no cadence capacity (R4, §9 contracts 2 and 4), and the
/// fired row of an occasion that never notifies, and the zero-capacity record after a run that throws (TF-07g).
/// In an extension only to keep `SchedulingPassOccasionTests`
/// under `type_body_length`; it shares that suite's `birthdays` provider and `quietEvenings`.
extension SchedulingPassOccasionTests {

    struct ZeroCapacityShape: Sendable, CustomTestStringConvertible {
        let name: String
        let window: ReminderWindow

        var testDescription: String { name }
    }

    /// The repositories refuse a window with no allowed days or no ranges (`validate()`), so every stored
    /// zero-capacity window is valid with quiet hours covering each range.
    static let zeroCapacityShapes = [
        // Quiet hours 17:00-20:00 cover the whole 18:00-19:00 range.
        ZeroCapacityShape(
            name: "quiet hours inside the day cover the range",
            window: PassFixture.eveningWindow(quiet: TimeRange(start: TimeOfDay(hour: 17), end: TimeOfDay(hour: 20)))),
        // Quiet hours 22:30-07:30 wrap midnight and cover the whole 01:00-06:00 range.
        ZeroCapacityShape(
            name: "quiet hours that wrap midnight cover the range",
            window: PassFixture.eveningWindow(start: 1, end: 6, quiet: quietEvenings)),
    ]

    /// Capacity applies to cadence only. An occasion is subject to quiet hours alone (§9 contract 4), so a
    /// contact whose window can never fire a cadence reminder keeps its birthday row at the occasion time.
    @Test(
        "A contact whose window has no cadence capacity still gets its occasion row",
        arguments: RepositoryContractBackend.allCases, zeroCapacityShapes
    )
    func zeroCapacityContactKeepsOccasionRows(
        backend: RepositoryContractBackend, shape: ZeroCapacityShape
    ) async throws {
        let fixture = try await PassFixture(backend: backend, occasions: try Self.birthdays(for: [1]))
        let contact = try await fixture.addContact(1, override: shape.window)

        try await fixture.pass.runFull()

        let row = try #require(try await fixture.occasionRow(contact, .birthday))
        #expect(row.scheduledFor == PassFixture.at("2026-06-12 09:00"))
        #expect(row.state == .pending)
        #expect(try await fixture.cadenceRow(contact) == nil)
        #expect(await fixture.pass.zeroCapacityContactIds == [contact.id])
    }

    /// A 23:00 birthday under quiet hours 22:30-07:30 (§9 contract 4), with `now` at its occurrence. No
    /// notification time exists, but the row's time has come, so the run writes it fired (§9 "Notification
    /// fired": every row a run writes at or before now is fired). A pass that wrote it pending would have the
    /// next run mark it fired. A run 30 minutes later, with the occurrence behind it, leaves the row alone
    /// instead of moving it to the next occurrence.
    @Test(
        "A never-notifying occasion that is due now is written fired and stays put",
        arguments: RepositoryContractBackend.allCases
    )
    func neverNotifyingOccasionDueNowIsWrittenFired(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(
            backend: backend, now: "2026-06-12 23:00",
            window: PassFixture.eveningWindow(quiet: Self.quietEvenings, occasionTime: TimeOfDay(hour: 23)),
            occasions: try Self.birthdays(for: [1]))
        let contact = try await fixture.addContact(1)
        let id = SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)

        try await fixture.pass.runFull()

        let written = try #require(try await fixture.row(id))
        #expect(written.scheduledFor == PassFixture.at("2026-06-12 23:00"))
        #expect(written.state == .fired)
        #expect(try await fixture.occasionRow(contact, .birthday) == nil)
        let writes = await fixture.reminders.writeCount

        try await fixture.pass.runFull()

        #expect(try await fixture.row(id) == written)
        #expect(await fixture.reminders.writeCount == writes)

        fixture.setNow("2026-06-12 23:30")
        try await fixture.pass.runFull()

        #expect(try await fixture.row(id) == written, "The fired row does not chase the clock.")
        #expect(await fixture.reminders.writeCount == writes)
    }

    // MARK: - Zero-capacity record across a throwing run (TF-07g)

    /// Every upsert for contact 2 throws. The snapshot lists contacts by id, so a run reaches 1, then 2, then 3;
    /// each test checks that order before its throwing run.
    private static func throwingFixture(_ backend: RepositoryContractBackend) async throws -> PassFixture {
        try await PassFixture(backend: backend, failUpsertsForContact: try contractUUID(7_002))
    }

    private static func setOverride(
        _ fixture: PassFixture, _ contact: Contact, _ window: ReminderWindow?
    ) async throws {
        _ = try await fixture.repositories.contacts.updateReminderWindowOverride(id: contact.id, window: window)
    }

    /// A (contact 1) is checked before B (contact 2) throws, so A's entry follows A's window on every run,
    /// throwing or not. Old code assigned the set only after all writes, so the throwing run kept run 1's set.
    @Test(
        "The zero-capacity record follows each contact a throwing run reached",
        arguments: RepositoryContractBackend.allCases
    )
    func zeroCapacityRecordFollowsEachContactTheRunReached(backend: RepositoryContractBackend) async throws {
        let fixture = try await Self.throwingFixture(backend)
        let zero = Self.zeroCapacityShapes[0].window
        let first = try await fixture.addContact(1, override: zero)
        try await fixture.pass.runFull()
        #expect(await fixture.pass.zeroCapacityContactIds == [first.id])

        try await Self.setOverride(fixture, first, nil)
        _ = try await fixture.addContact(2)
        let order = try await fixture.repositories.reminders.fetchSchedule().contacts.map(\.id)
        #expect(try #require(order.firstIndex(of: first.id)) < #require(order.firstIndex(of: contractUUID(7_002))))
        await #expect(throws: RepositoryFakeFailure.self) { try await fixture.pass.runFull() }
        #expect(await fixture.pass.zeroCapacityContactIds.contains(first.id) == false)

        try await Self.setOverride(fixture, first, zero)
        await #expect(throws: RepositoryFakeFailure.self) { try await fixture.pass.runFull() }
        #expect(await fixture.pass.zeroCapacityContactIds.contains(first.id))
    }

    /// C (contact 3) comes after B, so a run that throws at B never checks C. C keeps its last entry, which
    /// was true for its window then. Clearing the set at the start of a run would drop it.
    @Test(
        "The zero-capacity record keeps a contact a throwing run did not reach",
        arguments: RepositoryContractBackend.allCases
    )
    func zeroCapacityRecordKeepsAContactTheRunDidNotReach(backend: RepositoryContractBackend) async throws {
        let fixture = try await Self.throwingFixture(backend)
        let third = try await fixture.addContact(3, override: Self.zeroCapacityShapes[0].window)
        try await fixture.pass.runFull()
        #expect(await fixture.pass.zeroCapacityContactIds == [third.id])

        try await Self.setOverride(fixture, third, nil)
        _ = try await fixture.addContact(2)
        let order = try await fixture.repositories.reminders.fetchSchedule().contacts.map(\.id)
        let failingIndex = try #require(order.firstIndex(of: contractUUID(7_002)))
        #expect(failingIndex < (try #require(order.firstIndex(of: third.id))))
        await #expect(throws: RepositoryFakeFailure.self) { try await fixture.pass.runFull() }
        #expect(await fixture.pass.zeroCapacityContactIds == [third.id])
    }
}
