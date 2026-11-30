import Foundation
import Testing
@testable import Fondest

/// §9 contract 6 on screen, and the zoom-transition source for a contact
/// with more than one row.
///
/// Split out of `UpcomingViewModelStateTests` to keep that suite under the
/// type-body-length limit. Everything here is about one contact holding more
/// than one row: the pass moves a cadence row off an occasion's day, so
/// Upcoming shows one row per day (R10), and exactly one of a contact's rows
/// may declare the zoom source.
@MainActor
struct UpcomingViewModelDuplicateRowTests {

    /// The pass moves the cadence slot past an occasion day (§9 contract 6)
    /// and Upcoming shows the persisted rows, so the contact has one row on
    /// the birthday and the cadence row on a later day. The old code computed
    /// its own cadence row and showed both on the birthday (the R10 duplicate).
    @Test("A same-day occasion moves the cadence row off its day")
    func sameDayOccasionMovesTheCadenceRowOffItsDay() async throws {
        // Due tomorrow at 08:00 UTC, the birthday's day.
        let contact = UpcomingFixtures.contact(
            systemRef: "same-day-double-up",
            displayName: "Padmé Amidala",
            cadenceDays: 1,
            lastInteractedAt: UpcomingFixtures.now
        )
        let birthday = try #require(UpcomingFixtures.monthDay(daysAfterNow: 1))
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc),
            occasions: { contacts in
                contacts.map { ContactOccasion(contactId: $0.id, kind: .birthday, monthDay: birthday) }
            }
        )
        try await harness.scheduler.runFull()

        await harness.viewModel.load()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = UpcomingFixtures.utc
        let today = calendar.startOfDay(for: UpcomingFixtures.now)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let dayAfter = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let rows = harness.rows
        #expect(rows.filter { calendar.isDate($0.scheduledFor, inSameDayAs: tomorrow) }.map(\.kind) == [.birthday])
        let cadence = try #require(rows.first { $0.kind == .cadence })
        #expect(cadence.scheduledFor >= dayAfter)
    }

    @Test("Every contact owns exactly one transition source")
    func everyContactOwnsOneTransitionSource() async throws {
        let first = UpcomingFixtures.contact(
            systemRef: "transition-first",
            displayName: "Leia Organa",
            cadenceDays: 1
        )
        let second = UpcomingFixtures.contact(
            systemRef: "transition-second",
            displayName: "Luke Skywalker",
            cadenceDays: 1
        )
        let occasions = [first, second].enumerated().map { index, contact in
            ScheduledReminder(
                contactId: contact.id,
                kind: .birthday,
                scheduledFor: UpcomingFixtures.now.addingTimeInterval(TimeInterval(3_600 * (index + 1))),
                osNotificationId: "transition-occasion-\(index)"
            )
        }
        let cadenceRows = [first, second].map { UpcomingFixtures.cadenceRow(for: $0, at: UpcomingFixtures.now) }
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([first, second]),
            reminders: occasions + cadenceRows,
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        let rows = harness.rows
        let owners = harness.viewModel.transitionSourceRowIDs
        #expect(rows.count > owners.count)
        #expect(owners.count == 2)
        for contactId in [first.id, second.id] {
            let owned = rows.filter { $0.contactId == contactId && owners.contains($0.id) }
            #expect(owned.count == 1)
        }
    }

    @Test("One owner survives when a contact's rows land in different day groups")
    func transitionOwnerHoldsAcrossDayGroups() async throws {
        // The shipped fixture shape: a contact's cadence row falls on one day
        // and its occasion on another, so the two rows sit in different
        // sections. Grouping must not hand each section its own owner.
        let contact = UpcomingFixtures.contact(
            systemRef: "cross-day-owner",
            displayName: "Obi-Wan Kenobi",
            cadenceDays: 1
        )
        let laterOccasion = ScheduledReminder(
            contactId: contact.id,
            kind: .anniversary,
            scheduledFor: UpcomingFixtures.now.addingTimeInterval(4 * 86_400),
            osNotificationId: "cross-day-occasion"
        )
        let harness = await UpcomingHarness(
            contacts: StubContactRepository([contact]),
            reminders: [laterOccasion, UpcomingFixtures.cadenceRow(for: contact, at: UpcomingFixtures.now)],
            window: .allDayEveryDay(timezone: UpcomingFixtures.utc)
        )

        await harness.viewModel.load()

        let rows = harness.rows
        #expect(rows.count == 2)
        #expect(harness.viewModel.groups.count == 2)
        let owners = harness.viewModel.transitionSourceRowIDs
        #expect(rows.filter { owners.contains($0.id) }.count == 1)

        // The non-owning row still carries the contact id, so its tap target
        // is unaffected — only the zoom source is elected.
        #expect(rows.allSatisfy { $0.contactId == contact.id })
    }
}
