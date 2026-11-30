import Foundation
import Testing
@testable import Fondest

/// Overdue's Caught up against the snapshot `recordInteraction` emits between
/// its writes (§14 PR22, "moves the contact out of Overdue instantly").
@MainActor
struct OverdueViewModelCaughtUpEmissionTests {

    nonisolated static let now = OverdueViewModelActionTests.now

    /// The cadence row's transition commits and emits first, while
    /// `lastInteractedAt` is still old. The gated log write holds the action
    /// in that gap. The old code rebuilt rows from that snapshot and put the
    /// row back.
    @Test("Caught up keeps the row hidden while the interaction write is still running")
    func caughtUpKeepsRowHiddenDuringIntermediateEmission() async throws {
        let contact = OverdueViewModelActionTests.overdueContact(
            lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let fired = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contact.id, kind: .cadence),
            contactId: contact.id,
            kind: .cadence,
            scheduledFor: Self.now.addingTimeInterval(-3_600),
            osNotificationId: "contact-\(contact.id.uuidString)-cadence",
            state: .fired
        )
        let contacts = StubContactRepository([contact])
        let reminders = StubReminderRepository([fired], schedule: contacts)
        let gate = AsyncGate()
        let interactions = StubInteractionRepository()
        let viewModel = OverdueViewModelActionTests.viewModel(
            contacts: contacts,
            interactions: GatedAppendInteractionRepository(wrapped: interactions, gate: gate),
            reminders: reminders
        )
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        let action = Task { await viewModel.markCaughtUp(contactId: contact.id) }
        await gate.waitUntilArrived()
        // The transition has emitted. Give the observer every chance to
        // apply it; a bounded poll, since the fixed code never shows the row.
        var reappeared = false
        for _ in 0..<200 where !reappeared {
            await Task.yield()
            reappeared = viewModel.rows.contains { $0.contactId == contact.id }
        }
        #expect(!reappeared, "the intermediate snapshot must not put the row back")

        await gate.open()
        #expect(await action.value)
        #expect(viewModel.rows.isEmpty)
        #expect(await interactions.appendedLogs().count == 1)
    }
}

/// Parks every `append` on `gate`, then writes through.
private struct GatedAppendInteractionRepository: InteractionRepository {
    let wrapped: any InteractionRepository
    let gate: AsyncGate

    func fetchRecent(forContact contactId: UUID, limit: Int) async throws -> [InteractionLog] {
        try await wrapped.fetchRecent(forContact: contactId, limit: limit)
    }

    func append(_ log: InteractionLog) async throws {
        await gate.wait()
        try await wrapped.append(log)
    }
}

/// Overdue's Snooze against a snapshot from some other write (a pass run, a
/// notification action) that lands while the snooze write is still held.
@MainActor
struct OverdueViewModelSnoozeEmissionTests {

    nonisolated static let now = OverdueViewModelActionTests.now

    /// The old code removed the row but did not hide it, so the foreign
    /// snapshot, which still computes the contact as overdue, put it back.
    @Test("Snooze keeps the row hidden through a foreign emission and restores it when the write fails")
    func snoozeKeepsRowHiddenUntilWriteFails() async throws {
        let contact = OverdueViewModelActionTests.overdueContact(
            lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let bystander = OverdueViewModelActionTests.overdueContact(lastInteractedAt: Self.now)
        let contacts = StubContactRepository([contact, bystander])
        let reminders = StubReminderRepository(schedule: contacts)
        let gate = AsyncGate()
        let gated = GatedUpsertReminderRepository(wrapped: reminders, gate: gate, fails: true)
        let viewModel = OverdueViewModel(
            contacts: contacts,
            reminders: reminders,
            scheduler: SchedulingPass(
                reminders: gated,
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )
        await viewModel.load()
        #expect(viewModel.rows.map(\.contactId) == [contact.id])

        let action = Task { await viewModel.snooze(contactId: contact.id) }
        await gate.waitUntilArrived()
        // A write from elsewhere, straight to the store, so it emits.
        try await reminders.upsert(
            UpcomingFixtures.cadenceRow(for: bystander, at: Self.now.addingTimeInterval(3 * 86_400)))
        var reappeared = false
        for _ in 0..<200 where !reappeared {
            await Task.yield()
            reappeared = viewModel.rows.contains { $0.contactId == contact.id }
        }
        #expect(!reappeared, "a foreign snapshot must not put the row back while the snooze runs")

        await gate.open()
        #expect(await action.value == false)
        #expect(viewModel.rows.map(\.contactId) == [contact.id], "a failed snooze brings the row back")
    }
}
