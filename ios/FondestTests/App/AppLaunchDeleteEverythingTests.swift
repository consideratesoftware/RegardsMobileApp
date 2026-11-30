import Foundation
import Testing
@testable import Fondest

/// Delete everything (TF-15, §10 item 7): the coordinator wipes the
/// database, the OS notifications, the sidecar and the occasion cache, and
/// returns to the first onboarding step on the same runtime.
@MainActor
struct AppLaunchDeleteEverythingTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func person(_ ref: String, _ given: String) -> SystemContact {
        SystemContact(identifier: ref, givenName: given, familyName: "Delete", phoneNumbers: [], emailAddresses: [])
    }

    struct Harness {
        let environment: AppEnvironment
        let source: MutableContactsSource
        let notifications: ScriptedNotifications
        let occasionStore: OccasionStore
        let sidecar: MissingContactRefStore
        let launch: AppLaunchCoordinator
    }

    /// A completed launch on an in-memory database with one row in every table
    /// (`seedOneRowPerTable`, whose trial started 115 days before `now`), and
    /// 1 Contacts card, imported by the launch reconcile.
    static func readyHarness(
        data: (any AppDataRepository)? = nil,
        billing: (any Billing)? = nil
    ) async throws -> Harness {
        // A local copy: a Sendable closure can't read the main-actor static.
        let now = Self.now
        let base = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let environment = AppEnvironment(
            contacts: base.contacts, groups: base.groups, reminders: base.reminders,
            interactions: base.interactions, window: base.window, profile: base.profile,
            data: data ?? base.data)
        try await seedOneRowPerTable(RepositoryContractRepositories(
            contacts: base.contacts, groups: base.groups, reminders: base.reminders,
            interactions: base.interactions, window: base.window, profile: base.profile,
            data: try #require(base.data)))
        let source = MutableContactsSource(status: .authorized, contacts: [person("delete-1", "Ada")])
        let notifications = ScriptedNotifications(status: .authorized, clock: { now })
        let occasionStore = OccasionStore(contacts: source, calendar: nil, clock: { now })
        let sidecar = try MissingContactRefStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("DeleteEverythingTests-\(UUID().uuidString)", isDirectory: true))
        let launch = AppLaunchCoordinator(dependencies: .init(
            makeRuntime: {
                try await AppRuntime.makeProduction(
                    environment: environment, clock: { now }, notifications: notifications,
                    occasionStore: occasionStore)
            },
            contactsSource: source,
            clock: { now },
            missingContactRefStore: sidecar,
            notifications: notifications
        ))
        launch.attach(billing: billing)
        await launch.start()
        #expect(launch.phase == .ready)
        return Harness(
            environment: environment, source: source, notifications: notifications,
            occasionStore: occasionStore, sidecar: sidecar, launch: launch)
    }

    static func expectFirstLaunchData(_ environment: AppEnvironment) async throws {
        #expect(try await environment.contacts.fetchAll().isEmpty)
        #expect(try await environment.groups.fetchAll().isEmpty)
        #expect(try await environment.groups.dismissedPairKeys().isEmpty)
        let schedule = try await environment.reminders.fetchSchedule()
        #expect(schedule.reminders.isEmpty && schedule.contacts.isEmpty)
        #expect(try await environment.window.fetchGlobal() == ReminderWindow.defaultV1(timezone: .current))
        let profile = try await environment.profile.fetch()
        #expect(profile.onboardingCompletedAt == nil)
        #expect(profile.defaultChannel == .sms)
        #expect(profile.trialStartedAt == AppDataContractTests.trialStart)
    }

    @Test("Delete everything returns to the concept step with first-launch data")
    func deleteEverythingReturnsToTheConceptStep() async throws {
        let harness = try await Self.readyHarness()
        #expect(try await harness.environment.contacts.fetchAll().count == 2)
        harness.launch.onboardingStep = .contacts

        #expect(await harness.launch.deleteEverything())

        #expect(harness.launch.phase == .onboarding)
        #expect(harness.launch.onboardingStep == .concept)
        #expect(harness.launch.statusMessage == nil)
        try await Self.expectFirstLaunchData(harness.environment)
    }

    @Test("Delete everything removes every notification and the badge")
    func deleteEverythingRemovesEveryNotificationAndTheBadge() async throws {
        let harness = try await Self.readyHarness()
        #expect(await !harness.notifications.pendingRequests().isEmpty)

        #expect(await harness.launch.deleteEverything())

        #expect(await harness.notifications.removeAllCalls == 1)
        #expect(await harness.notifications.pendingRequests().isEmpty)
    }

    @Test("Delete everything clears the archive-debounce sidecar and the occasion cache")
    func deleteEverythingClearsTheSidecarAndTheOccasionCache() async throws {
        let harness = try await Self.readyHarness()
        try harness.sidecar.save(["deadbeef": Self.now])
        #expect(await harness.occasionStore.unknownSources().isEmpty)

        #expect(await harness.launch.deleteEverything())

        #expect(harness.sidecar.load().isEmpty)
        #expect(harness.launch.previouslyMissingContactRefs.isEmpty)
        #expect(await harness.occasionStore.unknownSources() == [.contacts, .calendar])
    }

    /// Without the wait, the erase would run while the reconcile is parked and
    /// the reconcile would then import the late card into the empty database.
    @Test("Delete everything waits for a reconcile in flight")
    func deleteEverythingWaitsForAReconcileInFlight() async throws {
        let harness = try await Self.readyHarness()
        harness.source.holdReads(count: 1)
        let foreground = Task { await harness.launch.handleSceneActivation() }
        #expect(await eventually { harness.source.heldReadCountValue() == 1 })
        harness.source.setContacts([Self.person("delete-1", "Ada"), Self.person("delete-late", "Late")])

        let delete = Task { await harness.launch.deleteEverything() }
        for _ in 0..<20 { await Task.yield() }
        #expect(harness.launch.phase == .ready)
        harness.source.releaseHeldRead(at: 0, as: .authorized)

        #expect(await delete.value)
        await foreground.value
        #expect(try await harness.environment.contacts.fetchAll().isEmpty)
    }

    @Test("A Contacts change after Delete everything imports nothing during onboarding")
    func deleteEverythingStopsStoreChangeObservation() async throws {
        let harness = try await Self.readyHarness()
        #expect(await harness.launch.deleteEverything())
        let passes = harness.launch.reconciliationCount

        harness.source.setContacts([Self.person("delete-2", "Bea")])
        harness.source.simulateChange()
        for _ in 0..<20 {
            await Task.yield()
            pumpRunLoopBriefly()
        }

        #expect(harness.launch.reconciliationCount == passes)
        #expect(try await harness.environment.contacts.fetchAll().isEmpty)
    }

    /// Lock exception (owner brief 2026-11-28): a user can always remove their data.
    @Test("Delete everything runs while locked and opens no paywall")
    func deleteEverythingRunsWhileLocked() async throws {
        let now = Self.now
        let harness = try await Self.readyHarness(billing: DebugBilling(entitlement: .ended, clock: { now }))
        let store = try #require(harness.launch.entitlement)
        await store.refresh()
        #expect(store.isLocked)

        #expect(await harness.launch.deleteEverything())

        #expect(!store.isPaywallPresented)
        #expect(try await harness.environment.contacts.fetchAll().isEmpty)
    }

    @Test("A failed erase keeps the data and the notifications, stays ready, and keeps reconciling")
    func failedEraseKeepsDataAndStaysReady() async throws {
        let harness = try await Self.readyHarness(data: RefusingAppData())
        let pending = await harness.notifications.pendingRequests()
        #expect(!pending.isEmpty)

        #expect(await !harness.launch.deleteEverything())

        #expect(harness.launch.phase == .ready)
        #expect(await harness.notifications.removeAllCalls == 0)
        #expect(await harness.notifications.pendingRequests() == pending)
        #expect(try await harness.environment.contacts.fetchAll().count == 2)
        let passes = harness.launch.reconciliationCount
        harness.source.setContacts([Self.person("delete-1", "Ada"), Self.person("delete-2", "Bea")])
        harness.source.simulateChange()
        #expect(await eventuallyPumpingRunLoop { harness.launch.reconciliationCount == passes + 1 })
        #expect(try await harness.environment.contacts.fetchAll().count == 3)
    }

    /// The seeded trial started 115 days before `now`, and the billing has no
    /// first-download date, so the stored start alone keeps the trial ended.
    @Test("A trial that ended stays ended after Delete everything and a relaunch")
    func deleteKeepsAnEndedTrialEnded() async throws {
        let harness = try await Self.readyHarness()
        #expect(await harness.launch.deleteEverything())
        let now = Self.now
        let environment = harness.environment

        let relaunch = AppLaunchCoordinator(dependencies: .init(
            makeRuntime: { try await AppRuntime.makeProduction(environment: environment, clock: { now }) },
            contactsSource: harness.source,
            clock: { now }
        ))
        relaunch.attach(billing: NoFirstDownloadBilling())
        await relaunch.start()

        #expect(relaunch.phase == .onboarding)
        #expect(try await harness.environment.profile.fetch().trialStartedAt == AppDataContractTests.trialStart)
        let store = try #require(relaunch.entitlement)
        #expect(await store.refresh() == .free)
    }

    @Test("Onboarding after Delete everything imports the Contacts cards again, once")
    func onboardingAfterDeleteImportsAgain() async throws {
        let harness = try await Self.readyHarness()
        #expect(await harness.launch.deleteEverything())
        harness.source.setContacts([Self.person("delete-1", "Ada"), Self.person("delete-2", "Bea")])

        try await Self.onboardAgain(harness)

        let refs = try await harness.environment.contacts.fetchAll().map(\.systemContactRef).sorted()
        #expect(refs == ["delete-1", "delete-2"])
    }

    /// Amendment 1: `isErasing` is cleared on success too, so the foreground
    /// reconcile and a second Delete everything still run.
    @Test("After Delete everything and onboarding, a foreground still imports and a second delete runs")
    func deleteEverythingThenOnboardingKeepsForegroundReconcile() async throws {
        let harness = try await Self.readyHarness()
        #expect(await harness.launch.deleteEverything())
        try await Self.onboardAgain(harness)
        harness.source.setContacts([Self.person("delete-1", "Ada"), Self.person("delete-3", "Cy")])

        await harness.launch.handleSceneActivation()

        let refs = try await harness.environment.contacts.fetchAll().map(\.systemContactRef).sorted()
        #expect(refs == ["delete-1", "delete-3"])
        #expect(await harness.launch.deleteEverything())
        #expect(harness.launch.phase == .onboarding)
    }

    static func onboardAgain(_ harness: Harness) async throws {
        harness.launch.showContactsStep()
        await harness.launch.requestContactsAndImport()
        #expect(harness.launch.onboardingStep == .starter)
        await harness.launch.finishOnboarding()
        #expect(harness.launch.phase == .ready)
        #expect(try await harness.environment.profile.fetch().onboardingCompletedAt != nil)
    }
}

/// An erase and an export that always throw, as a full disk would.
private struct RefusingAppData: AppDataRepository {
    struct Refused: Error {}
    func exportJSON(exportedAt: Date) async throws -> Data { throw Refused() }
    func eraseAll() async throws { throw Refused() }
}

/// No App Store first-download date and no purchase, so the tier comes from
/// the stored trial start alone.
@MainActor
private final class NoFirstDownloadBilling: Billing {
    func products(_ ids: [String]) async throws -> [BillingProduct] { [] }
    func purchase(_ id: String) async -> PurchaseOutcome { .failed }
    func ownedProductIDs() async -> Set<String> { [] }
    func firstDownloadDate() async -> Date? { nil }
    func restore() async -> RestoreOutcome { .nothingToRestore }
    func transactionUpdates() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}
