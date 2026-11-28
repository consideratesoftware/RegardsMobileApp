import Foundation
import Testing
@testable import Regards

/// `SchedulingPass.Interaction.opened` (TF-08): opening a channel from the app
/// counts as caught up. It clears the cadence row in the same lock span, logs
/// `reminder_tap` with the channel, and schedules the next cycle. Kept apart
/// from `SchedulingPassCaughtUpTests` for SwiftLint's type body limit.
struct SchedulingPassOpenedChannelTests {

    @Test(
        "Opening a channel logs reminder_tap and clears the fired cadence row",
        .timeLimit(.minutes(1)),
        arguments: RepositoryContractBackend.allCases
    )
    func openedChannelLogsReminderTapAndClearsTheCadenceRow(backend: RepositoryContractBackend) async throws {
        // 18:30 is inside the 18:00 slot, so the run writes the row already fired.
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30")
        let contact = try await fixture.addContact(1)
        try await fixture.pass.runFull()
        let fired = try #require(try await fixture.row(fixture.cadenceID(contact)))
        #expect(fired.state == .fired)

        fixture.setNow("2026-06-10 18:45")
        let logged = try await fixture.pass.recordInteraction(contactId: contact.id, .opened(.whatsapp))

        #expect(logged)
        let logs = try await fixture.repositories.interactions.fetchRecent(forContact: contact.id, limit: 10)
        #expect(logs.count == 1)
        #expect(logs.first?.source == .reminderTap)
        #expect(logs.first?.channel == .whatsapp)
        let updated = try #require(try await fixture.repositories.contacts.fetch(id: contact.id))
        #expect(updated.lastInteractedAt == fixture.clock.now())
        // The fired row is gone; the next cycle's pending row sits at its id, a cadence later.
        let next = try #require(try await fixture.cadenceRow(contact))
        #expect(next.state == .pending)
        #expect(next.scheduledFor >= fixture.clock.now().addingTimeInterval(7 * 86_400))
        // Nothing left for a full run to change.
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(try await fixture.row(next.id) == next)
        #expect(await fixture.reminders.writeCount == writes)
    }

    @Test(
        "Opening a channel for an archived contact throws, restores the row and logs nothing",
        .timeLimit(.minutes(1)),
        arguments: RepositoryContractBackend.allCases
    )
    func openedChannelForArchivedContactThrowsAndRestoresTheRow(backend: RepositoryContractBackend) async throws {
        let fixture = try await PassFixture(backend: backend, now: "2026-06-10 18:30")
        let contact = try await fixture.addContact(2, archivedAt: PassFixture.at("2026-06-01 10:00"))
        let fired = ScheduledReminder(
            id: fixture.cadenceID(contact),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: PassFixture.at("2026-06-10 18:00"),
            osNotificationId: "contact-\(contact.id.uuidString)-cadence",
            state: .fired,
            firedCycle: PassFixture.at("2026-05-08 10:00")
        )
        try await fixture.repositories.reminders.upsert(fired)

        await #expect(throws: (any Error).self) {
            try await fixture.pass.recordInteraction(contactId: contact.id, .opened(.sms))
        }

        // The schedule snapshot skips an archived contact's rows, so check the state by a no-op transition:
        // it matches only a row that is back to `fired`.
        let isFired = try await fixture.repositories.reminders.transitionState(id: fired.id, from: .fired, to: .fired)
        #expect(isFired)
        #expect(try await fixture.repositories.interactions.fetchRecent(forContact: contact.id, limit: 10).isEmpty)
    }
}
