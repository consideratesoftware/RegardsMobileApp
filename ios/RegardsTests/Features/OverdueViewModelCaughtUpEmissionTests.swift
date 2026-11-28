import Foundation
import Testing
@testable import Regards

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
