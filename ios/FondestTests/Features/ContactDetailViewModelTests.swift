import Foundation
import Testing
@testable import Fondest

/// Load, failure, derived-string, and action coverage for
/// `ContactDetailViewModel` (R24 — this VM previously had only
/// `ContactDetailInteractionLabelTests`' spoken-label coverage). The action
/// tests (`markCaughtUp`, `logOther`) lock in ARCHITECTURE.md §14 PR22: both
/// persist through `ContactRepository`/`InteractionRepository` directly, and
/// both also clear any pending snooze through `SchedulingPass.recordInteraction` —
/// `ScheduledReminder`'s sole writer stays `SchedulingPass` (decision #36),
/// never a direct write from this view model.
@MainActor
struct ContactDetailViewModelTests {

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func contact(
        id: UUID = UUID(),
        priorityTier: PriorityTier = .close,
        cadenceDays: Int? = 14,
        preferredChannel: Channel = .whatsapp,
        lastInteractedAt: Date? = nil,
        createdAt: Date = now.addingTimeInterval(-100 * 86_400)
    ) -> Contact {
        Contact(
            id: id,
            systemContactRef: "sys-\(id.uuidString)",
            displayName: "Leia Organa",
            tracked: true,
            cadenceDays: cadenceDays,
            priorityTier: priorityTier,
            preferredChannel: preferredChannel,
            preferredChannelValue: "+14155550140",
            lastInteractedAt: lastInteractedAt,
            createdAt: createdAt
        )
    }

    // MARK: - Load

    @Test("A successful load exposes the contact and its recent interactions")
    func loadExposesContactAndInteractions() async throws {
        let contact = Self.contact()
        let log = InteractionLog(
            contactId: contact.id,
            occurredAt: Self.now.addingTimeInterval(-86_400),
            source: .manual,
            channel: .phoneCall
        )
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository([log]),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository([log]),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.contact?.id == contact.id)
        #expect(viewModel.interactions.count == 1)
        #expect(viewModel.interactions[0].id == log.id)
    }

    @Test("A failing contact fetch clears contact and interactions")
    func failedLoadClearsState() async throws {
        let contacts = StubContactRepository.failing()
        let viewModel = ContactDetailViewModel(
            contactId: UUID(),
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.contact == nil)
        #expect(viewModel.interactions.isEmpty)
    }

    @Test("A failing interaction fetch clears contact and interactions even though the contact read succeeded")
    func failedInteractionFetchClearsState() async throws {
        let contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository.failing(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository.failing(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.contact == nil)
        #expect(viewModel.interactions.isEmpty)
    }

    // MARK: - Derived strings

    @Test(
        "priorityLabel maps every tier to its spoken phrase",
        arguments: [
            (PriorityTier.innerCircle, "inner circle"),
            (PriorityTier.close, "close friend"),
            (PriorityTier.regular, "regular"),
            (PriorityTier.acquaintance, "acquaintance"),
        ]
    )
    func priorityLabelMapsEveryTier(tier: PriorityTier, expected: String) async throws {
        let contact = Self.contact(priorityTier: tier)
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.priorityLabel == expected)
    }

    @Test("cadenceLabel reports 'not tracked' when the contact has no cadence")
    func cadenceLabelReportsNotTracked() async throws {
        let contact = Self.contact(cadenceDays: nil)
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.cadenceLabel == "not tracked")
    }

    @Test("lastTalkedLabel reports 'never' when the contact has no interaction")
    func lastTalkedLabelReportsNever() async throws {
        let contact = Self.contact(lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )

        await viewModel.load()

        #expect(viewModel.lastTalkedLabel == "never")
    }

    @Test("overdueSummary reports overdue days once the cadence has elapsed")
    func overdueSummaryReportsOverdueDays() async throws {
        let contact = Self.contact(cadenceDays: 7, lastInteractedAt: Self.now.addingTimeInterval(-10 * 86_400))
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
                return calendar
            }()
        )

        await viewModel.load()

        #expect(viewModel.overdueSummary.isOverdue)
        #expect(viewModel.overdueSummary.days == 3)
    }

    // MARK: - Actions (R11 / PR22)

    @Test("Caught up logs the interaction against the preferred channel and moves lastInteractedAt")
    func markCaughtUpPersistsAndReloads() async throws {
        let contact = Self.contact(preferredChannel: .signal, lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: interactions,
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: interactions,
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )
        await viewModel.load()

        await viewModel.markCaughtUp()

        #expect(viewModel.contact?.lastInteractedAt == Self.now)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        #expect(logs[0].channel == .signal)
        #expect(viewModel.interactions.count == 1)
    }

    @Test("Log other logs the interaction against the chosen channel, not the preferred one")
    func logOtherPersistsChosenChannel() async throws {
        let contact = Self.contact(preferredChannel: .whatsapp, lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: interactions,
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: interactions,
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { Self.now }
            ),
            clock: { Self.now }
        )
        await viewModel.load()

        await viewModel.logOther(channel: .email)

        #expect(viewModel.contact?.lastInteractedAt == Self.now)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .manual)
        #expect(logs[0].channel == .email)
    }

    @Test("A logged open reloads the interactions and clears overdue")
    func openChannelReloadsAfterLoggedSuccess() async throws {
        let contact = Self.contact(lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400))
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: interactions,
            scheduler: makeScheduler(
                reminders: StubReminderRepository(), contacts: contacts,
                interactions: interactions, clock: { Self.now }),
            clock: { Self.now }
        )
        await viewModel.load()
        #expect(viewModel.overdueSummary.isOverdue)
        let linker = RecordingDeepLinker()

        let alert = await viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        #expect(linker.opened.map(\.absoluteString) == ["https://wa.me/14155550140"])
        #expect(viewModel.interactions.map(\.descriptionLabel) == ["WhatsApp · opened"])
        #expect(!viewModel.overdueSummary.isOverdue)
    }

    @Test("A successful open posts one announcement; a call channel posts none")
    func successfulOpenAnnounces() async {
        let recorder = OpenAnnouncementRecorder()
        let message = ChannelAction.openedAnnouncement(channel: .whatsapp, name: "Leia Organa")
        #expect(message == "Opened WhatsApp for Leia Organa. Marked caught up")
        #expect(ChannelAction.openedAnnouncement(channel: .phoneCall, name: "Leia Organa") == nil)
        #expect(ChannelAction.openedAnnouncement(channel: .facetime, name: "Leia Organa") == nil)

        let announcer = RowActionAnnouncer()
        announcer.fire(
            message ?? "",
            effects: RowActionAccessibilityEffects(
                announce: { recorder.announcements.append($0) },
                didFocus: {}
            ),
            focus: {}
        )

        let settled = await waitUntil { recorder.announcements.count == 1 }
        #expect(settled)
        #expect(recorder.announcements == ["Opened WhatsApp for Leia Organa. Marked caught up"])
    }
}

/// The guard `ContactDetailScreen`'s Open button runs before it announces,
/// fed with real `openChannel` results. Its own suite because
/// `ContactDetailViewModelTests` is at SwiftLint's type body limit.
@MainActor
struct ContactDetailOpenAnnouncementTests {

    nonisolated static let now = ContactDetailViewModelTests.now

    @Test("The Open button announces a logged open and stays quiet when the open shows an alert")
    func openAnnouncementFollowsTheAlert() async throws {
        let contact = ContactDetailViewModelTests.contact(
            lastInteractedAt: Self.now.addingTimeInterval(-30 * 86_400)
        )
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: interactions,
            scheduler: makeScheduler(
                reminders: StubReminderRepository(), contacts: contacts,
                interactions: interactions, clock: { Self.now }),
            clock: { Self.now }
        )
        await viewModel.load()
        let opened = await viewModel.openChannel(contactId: contact.id, using: RecordingDeepLinker().linker)
        #expect(opened == nil)
        #expect(ContactDetailScreen.openAnnouncement(alert: opened, contact: contact)
            == "Opened WhatsApp for Leia Organa. Marked caught up")

        let failing = StubInteractionRepository.failing()
        let failingViewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: failing,
            scheduler: makeScheduler(
                reminders: StubReminderRepository(), contacts: contacts,
                interactions: failing, clock: { Self.now }),
            clock: { Self.now }
        )
        let alert = await failingViewModel.openChannel(contactId: contact.id, using: RecordingDeepLinker().linker)
        #expect(alert?.title == "Couldn't log this")
        #expect(ContactDetailScreen.openAnnouncement(alert: alert, contact: contact) == nil)

        var call = contact
        call.preferredChannel = .phoneCall
        #expect(ContactDetailScreen.openAnnouncement(alert: nil, contact: call) == nil)
    }
}

@MainActor
private final class OpenAnnouncementRecorder {
    var announcements: [String] = []
}
