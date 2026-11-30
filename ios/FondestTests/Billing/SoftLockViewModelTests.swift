import Foundation
import Testing
@testable import Fondest

/// TF-14 part 2. While the trial has ended, Overdue, Upcoming and Contact
/// Detail write nothing: each write returns false and asks for the paywall.
/// A channel open still opens the app but logs nothing. Trial and lifetime
/// write as before. The store is `lockedStore(_:now:)` over `DebugBilling`.
@MainActor
struct SoftLockViewModelTests {
    typealias Fixture = SoftLockFixture

    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Locked writes

    @Test("A locked Overdue Caught up writes nothing, keeps the row and asks for the paywall")
    func overdueCaughtUpLockedWritesNothing() async throws {
        let store = await lockedStore(.ended, now: Self.now).store
        let fixture = Fixture()
        let viewModel = fixture.overdue(store)
        await viewModel.load()

        #expect(await viewModel.markCaughtUp(contactId: fixture.contact.id) == false)

        #expect(viewModel.rows.map(\.contactId) == [fixture.contact.id])
        try await fixture.expectUntouched()
        #expect(store.isPaywallPresented)
    }

    @Test("A locked Overdue Snooze writes nothing, keeps the row and asks for the paywall")
    func overdueSnoozeLockedWritesNothing() async throws {
        let store = await lockedStore(.ended, now: Self.now).store
        let fixture = Fixture()
        let viewModel = fixture.overdue(store)
        await viewModel.load()

        #expect(await viewModel.snooze(contactId: fixture.contact.id) == false)

        #expect(viewModel.rows.map(\.contactId) == [fixture.contact.id])
        try await fixture.expectUntouched()
        #expect(store.isPaywallPresented)
    }

    @Test("A locked Upcoming Caught up writes nothing, keeps the row and asks for the paywall")
    func upcomingCaughtUpLockedWritesNothing() async throws {
        let store = await lockedStore(.ended, now: Self.now).store
        let fixture = Fixture()
        try await fixture.scheduler.runFull()
        let pending = try await fixture.reminders.fetchPending(forContact: fixture.contact.id)
        let viewModel = fixture.upcoming(store)
        await viewModel.load()
        #expect(viewModel.totalCount == 1)

        #expect(await viewModel.markCaughtUp(contactId: fixture.contact.id) == false)

        #expect(viewModel.totalCount == 1)
        #expect(await fixture.interactions.appendedLogs().isEmpty)
        #expect(try await fixture.reminders.fetchPending(forContact: fixture.contact.id) == pending)
        #expect(store.isPaywallPresented)
    }

    @Test(
        "A locked Contact Detail Caught up, Snooze or Log other writes nothing and asks for the paywall",
        arguments: DetailAction.allCases
    )
    func contactDetailCaughtUpSnoozeLogOtherLockedWriteNothing(action: DetailAction) async throws {
        let store = await lockedStore(.ended, now: Self.now).store
        let fixture = Fixture()
        let viewModel = fixture.contactDetail(store)
        await viewModel.load()

        #expect(await action.run(on: viewModel) == false)

        try await fixture.expectUntouched()
        #expect(viewModel.interactions.isEmpty)
        #expect(store.isPaywallPresented)
    }

    // The screen asks this before it opens Log other's sheet, the window
    // editor or the channel sheet.
    @Test("Contact Detail's entry gate asks for the paywall only while locked")
    func contactDetailAllowsChangeLockedAsksPaywall() async {
        let locked = await lockedStore(.ended, now: Self.now).store
        let lockedViewModel = Fixture().contactDetail(locked)
        #expect(lockedViewModel.isLocked)
        #expect(lockedViewModel.allowsChange() == false)
        #expect(locked.isPaywallPresented)

        let trial = await lockedStore(.trial, now: Self.now).store
        let trialViewModel = Fixture().contactDetail(trial)
        #expect(!trialViewModel.isLocked)
        #expect(trialViewModel.allowsChange())
        #expect(!trial.isPaywallPresented)

        let noBilling = Fixture().contactDetail(nil)
        #expect(!noBilling.isLocked)
        #expect(noBilling.allowsChange())
    }

    // MARK: Unlocked writes

    @Test(
        "Trial and lifetime write as before and never ask for the paywall",
        arguments: UnlockedTier.allCases, WriteAction.allCases
    )
    func actionsInTrialAndLifetimeWriteAsBefore(tier: UnlockedTier, action: WriteAction) async throws {
        let store = await lockedStore(tier.scenario, now: Self.now).store
        let fixture = Fixture()
        try await fixture.scheduler.runFull()

        let wrote = await action.run(fixture, store)

        #expect(wrote)
        #expect(!store.isPaywallPresented)
        let logs = await fixture.interactions.appendedLogs()
        if action.isSnooze {
            #expect(logs.isEmpty)
            #expect(try await fixture.scheduler.pendingSnoozeDate(contactId: fixture.contact.id) != nil)
        } else {
            #expect(logs.count == 1)
            let stored = try #require(try await fixture.contacts.fetch(id: fixture.contact.id))
            #expect(stored.lastInteractedAt == Self.now)
        }
    }

    // MARK: Channel opens

    @Test(
        "A locked channel open opens the app and logs nothing; in the trial it logs a reminder tap",
        arguments: OpenScreen.allCases
    )
    func lockedChannelOpenOpensAppAndLogsNothing(screen: OpenScreen) async throws {
        let locked = await lockedStore(.ended, now: Self.now).store
        let lockedFixture = Fixture()
        try await lockedFixture.scheduler.runFull()
        let linker = RecordingDeepLinker()

        let lockedResult = await screen.open(lockedFixture, locked, linker.linker)

        #expect(lockedResult.alert == nil)
        #expect(linker.opened.map(\.absoluteString) == ["https://wa.me/14155550140"])
        #expect(await lockedFixture.interactions.appendedLogs().isEmpty)
        #expect(lockedResult.contactStillListed)
        #expect(!locked.isPaywallPresented)

        let trial = await lockedStore(.trial, now: Self.now).store
        let trialFixture = Fixture()
        try await trialFixture.scheduler.runFull()

        let trialResult = await screen.open(trialFixture, trial, RecordingDeepLinker().linker)

        #expect(trialResult.alert == nil)
        #expect(await trialFixture.interactions.appendedLogs().map(\.source) == [.reminderTap])
    }

    @Test("Contact Detail says nothing after a locked open, and the usual line otherwise")
    func openAnnouncementIsNilWhileLocked() {
        let contact = Fixture().contact
        #expect(ContactDetailScreen.openAnnouncement(alert: nil, contact: contact, isLocked: true) == nil)
        #expect(ContactDetailScreen.openAnnouncement(alert: nil, contact: contact, isLocked: false)
            == "Opened WhatsApp for Leia Organa. Marked caught up")
    }

    @Test("A locked row tap hint never promises caught up", arguments: Channel.allCases)
    func lockedRowTapHintNeverPromisesCaughtUp(channel: Channel) {
        let locked = channel.rowTapHint(for: "Leia Organa", countsAsCaughtUp: false)
        #expect(!locked.contains("Counts as caught up"))
        if channel.recordsOnOpen, channel.actionPhrase(for: "Leia Organa") != nil {
            #expect(locked.hasSuffix("Unlock to count it as caught up."))
        }
        #expect(channel.rowTapHint(for: "Leia Organa", countsAsCaughtUp: true)
            == channel.rowTapHint(for: "Leia Organa"))
    }

    // MARK: Unlock

    @Test("Buying the unlock reopens writes on the same view model, with no relaunch")
    func unlockWithoutRelaunchReopensWrites() async throws {
        let store = await lockedStore(.ended, now: Self.now).store
        let fixture = Fixture()
        let viewModel = fixture.overdue(store)
        await viewModel.load()
        #expect(await viewModel.markCaughtUp(contactId: fixture.contact.id) == false)
        #expect(viewModel.isLocked)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)

        #expect(!viewModel.isLocked)
        #expect(await viewModel.markCaughtUp(contactId: fixture.contact.id))
        #expect(await fixture.interactions.appendedLogs().map(\.source) == [.reminderCaughtUp])
        #expect(viewModel.rows.isEmpty)
    }
}

// MARK: - Fixtures

/// One overdue WhatsApp contact (cadence 7 days, last contacted 10 days ago)
/// over stub repositories, and the view models that read it.
@MainActor
struct SoftLockFixture {
    let contact: Contact
    let contacts: StubContactRepository
    let interactions = StubInteractionRepository()
    let reminders: StubReminderRepository
    let scheduler: SchedulingPass
    let window = ReminderWindow.allDayEveryDay(timezone: UpcomingFixtures.utc, digestHorizonDays: 5)

    init() {
        let now = SoftLockViewModelTests.now
        contact = Contact(
            id: UUID(),
            systemContactRef: "sys-soft-lock",
            displayName: "Leia Organa",
            tracked: true,
            cadenceDays: 7,
            priorityTier: .close,
            preferredChannel: .whatsapp,
            preferredChannelValue: "+14155550140",
            lastInteractedAt: now.addingTimeInterval(-10 * 86_400)
        )
        contacts = StubContactRepository([contact])
        reminders = StubReminderRepository(schedule: contacts, window: window)
        scheduler = makeScheduler(reminders: reminders, contacts: contacts, interactions: interactions, clock: { now })
    }

    func overdue(_ store: EntitlementStore?) -> OverdueViewModel {
        OverdueViewModel(
            contacts: contacts, reminders: reminders, scheduler: scheduler,
            clock: { SoftLockViewModelTests.now }, entitlement: store
        )
    }

    func upcoming(_ store: EntitlementStore?) -> UpcomingViewModel {
        UpcomingViewModel(
            contacts: contacts, reminders: reminders, scheduler: scheduler, window: window,
            clock: { SoftLockViewModelTests.now }, entitlement: store
        )
    }

    func contactDetail(_ store: EntitlementStore?) -> ContactDetailViewModel {
        ContactDetailViewModel(
            contactId: contact.id, contacts: contacts, interactionsRepo: interactions, scheduler: scheduler,
            clock: { SoftLockViewModelTests.now }, entitlement: store
        )
    }

    /// No interaction, the same `lastInteractedAt`, and no snooze.
    func expectUntouched() async throws {
        #expect(await interactions.appendedLogs().isEmpty)
        let stored = try #require(try await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == contact.lastInteractedAt)
        #expect(try await scheduler.pendingSnoozeDate(contactId: contact.id) == nil)
    }
}

enum DetailAction: CaseIterable, Sendable {
    case caughtUp, snooze, logOther

    @MainActor
    func run(on viewModel: ContactDetailViewModel) async -> Bool {
        switch self {
        case .caughtUp: return await viewModel.markCaughtUp()
        case .snooze: return await viewModel.snooze()
        case .logOther: return await viewModel.logOther(channel: .sms)
        }
    }
}

enum UnlockedTier: CaseIterable, Sendable {
    case trial, lifetime

    var scenario: DebugBilling.Scenario {
        switch self {
        case .trial: return .trial
        case .lifetime: return .lifetime
        }
    }
}

enum WriteAction: CaseIterable, Sendable {
    case overdueCaughtUp, overdueSnooze, upcomingCaughtUp, detailCaughtUp, detailSnooze, detailLogOther

    var isSnooze: Bool { self == .overdueSnooze || self == .detailSnooze }

    @MainActor
    func run(_ fixture: SoftLockFixture, _ store: EntitlementStore) async -> Bool {
        let id = fixture.contact.id
        switch self {
        case .overdueCaughtUp:
            let viewModel = fixture.overdue(store)
            await viewModel.load()
            return await viewModel.markCaughtUp(contactId: id)
        case .overdueSnooze:
            let viewModel = fixture.overdue(store)
            await viewModel.load()
            return await viewModel.snooze(contactId: id)
        case .upcomingCaughtUp:
            let viewModel = fixture.upcoming(store)
            await viewModel.load()
            return await viewModel.markCaughtUp(contactId: id)
        case .detailCaughtUp:
            return await DetailAction.caughtUp.run(on: fixture.contactDetail(store))
        case .detailSnooze:
            return await DetailAction.snooze.run(on: fixture.contactDetail(store))
        case .detailLogOther:
            return await DetailAction.logOther.run(on: fixture.contactDetail(store))
        }
    }
}

enum OpenScreen: CaseIterable, Sendable {
    case overdue, upcoming, contactDetail

    /// Opens the channel from this screen's view model. `contactStillListed`
    /// is whether the contact still shows as due afterward.
    @MainActor
    func open(
        _ fixture: SoftLockFixture, _ store: EntitlementStore, _ linker: DeepLinker
    ) async -> (alert: ChannelAlert?, contactStillListed: Bool) {
        let id = fixture.contact.id
        switch self {
        case .overdue:
            let viewModel = fixture.overdue(store)
            await viewModel.load()
            let alert = await viewModel.openChannel(contactId: id, using: linker)
            return (alert, viewModel.rows.contains { $0.contactId == id })
        case .upcoming:
            let viewModel = fixture.upcoming(store)
            await viewModel.load()
            let alert = await viewModel.openChannel(contactId: id, using: linker)
            return (alert, viewModel.totalCount == 1)
        case .contactDetail:
            let viewModel = fixture.contactDetail(store)
            await viewModel.load()
            let alert = await viewModel.openChannel(contactId: id, using: linker)
            return (alert, viewModel.overdueSummary.isOverdue)
        }
    }
}
