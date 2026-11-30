import Foundation
import Testing
@testable import Fondest

/// TF-14 part 2. While the trial has ended, Caught up and Snooze from a
/// notification write nothing. Each one routes like a plain tap and opens
/// the paywall. An unknown tier never locks. Each test calls the handler
/// directly with a fresh router, the same as `NotificationOpenedRoutingTests`,
/// and shares the contact helpers in `NotificationActionHandlingTests.swift`.
@MainActor
struct NotificationActionLockTests {
    typealias Helpers = NotificationActionHandlingTests

    // MARK: Locked

    @Test(
        "A locked Caught up from a notification writes nothing, routes to the contact and opens the paywall",
        arguments: RepositoryContractBackend.allCases
    )
    func lockedCaughtUpWritesNothingAndOpensPaywall(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.ended))
        let store = try #require(harness.launch.entitlement)
        await store.refresh()
        #expect(store.isLocked)
        let contact = try await Helpers.seed(harness, id: 760, suffix: "locked-caught-up")
        try await harness.scheduler.snooze(contactId: contact.id)
        let snoozedUntil = try #require(try await harness.scheduler.pendingSnoozeDate(contactId: contact.id))
        let router = FondestIntentRouter()

        await harness.launch.handleNotificationAction(.caughtUp(contact.id), router: router)

        #expect(try await harness.repositories.interactions.fetchRecent(forContact: contact.id, limit: 10).isEmpty)
        let after = try #require(try await harness.repositories.contacts.fetch(id: contact.id))
        #expect(after.lastInteractedAt == contact.lastInteractedAt)
        #expect(try await harness.scheduler.pendingSnoozeDate(contactId: contact.id) == snoozedUntil)
        #expect(store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    @Test(
        "A locked Snooze from a notification writes nothing, routes to the contact and opens the paywall",
        arguments: RepositoryContractBackend.allCases
    )
    func lockedSnoozeWritesNothingAndOpensPaywall(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.ended))
        let store = try #require(harness.launch.entitlement)
        await store.refresh()
        let contact = try await Helpers.seed(harness, id: 761, suffix: "locked-snooze")
        let router = FondestIntentRouter()

        await harness.launch.handleNotificationAction(.snooze(contact.id), router: router)

        #expect(try await harness.scheduler.pendingSnoozeDate(contactId: contact.id) == nil)
        try await Helpers.expectUntouched(harness, contact)
        #expect(store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    // Fails on a gate that checks `isLocked` without reading an unread tier.
    @Test(
        "On a cold launch the gate reads the unread tier before it decides",
        arguments: RepositoryContractBackend.allCases
    )
    func coldLaunchUnreadTierIsReadBeforeDeciding(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.ended))
        let store = try #require(harness.launch.entitlement)
        #expect(store.tier == nil)
        let contact = try await Helpers.seed(harness, id: 762, suffix: "cold-unread")
        let router = FondestIntentRouter()

        await harness.launch.handleNotificationAction(.caughtUp(contact.id), router: router)

        #expect(store.tier == .free)
        try await Helpers.expectUntouched(harness, contact)
        #expect(store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    // On a cold launch the tab root's first read starts while the handler's
    // read is in flight, so the handler's read is not applied. This newer
    // read fails its profile read, so nothing is applied at all and the
    // tier stays nil. Fails on a gate that decides on `isLocked` after the
    // read instead of on the tier the read returned.
    @Test(
        "A newer refresh that starts during the gate's read can't let a locked Caught up write",
        arguments: RepositoryContractBackend.allCases
    )
    func newerRefreshDuringTheGateReadStillLocks(backend: RepositoryContractBackend) async throws {
        let profile = ScriptedProfileRepository(trialStartedAt: nil)
        let billing = GatedFirstReadBilling(wrapped: Self.billing(.ended))
        let harness = try await Self.readyHarness(backend: backend, billing: billing, profile: profile)
        let store = try #require(harness.launch.entitlement)
        let contact = try await Helpers.seed(harness, id: 763, suffix: "newer-refresh")
        let router = FondestIntentRouter()
        let launch = harness.launch

        let handler = Task { await launch.handleNotificationAction(.caughtUp(contact.id), router: router) }
        await billing.gate.waitUntilArrived()
        await profile.setFails(true)
        await store.refresh()
        await profile.setFails(false)
        await billing.gate.open()
        await handler.value

        try await Helpers.expectUntouched(harness, contact)
        #expect(store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    // The app was suspended when the trial ended, so the cached tier is
    // still trial. `isLocked` locks it without a read, the same rule the
    // in-app gates use. Fails when `isLocked` is `tier == .free` alone.
    @Test(
        "A trial that ended while the app was suspended locks the next Caught up",
        arguments: RepositoryContractBackend.allCases
    )
    func trialThatEndedWhileSuspendedLocks(backend: RepositoryContractBackend) async throws {
        let clock = MutableClock(Helpers.now)
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.trial), clock: clock)
        let store = try #require(harness.launch.entitlement)
        await store.refresh()
        #expect(store.tier == .trial)
        let contact = try await Helpers.seed(harness, id: 764, suffix: "trial-ended-suspended")
        let end = try #require(store.trialEndsAt)
        clock.advance(by: end.timeIntervalSince(clock.now()) + 60)
        let router = FondestIntentRouter()

        await harness.launch.handleNotificationAction(.caughtUp(contact.id), router: router)

        try await Helpers.expectUntouched(harness, contact)
        #expect(store.tier == .trial)
        #expect(store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    @Test(
        "A plain tap while locked only routes: no paywall and no write",
        arguments: RepositoryContractBackend.allCases
    )
    func lockedPlainTapOnlyRoutes(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.ended))
        let store = try #require(harness.launch.entitlement)
        await store.refresh()
        let contact = try await Helpers.seed(harness, id: 765, suffix: "locked-tap")
        let router = FondestIntentRouter()

        await harness.launch.handleNotificationAction(.opened(contact.id), router: router)

        try await Helpers.expectUntouched(harness, contact)
        #expect(!store.isPaywallPresented)
        Self.expectRouted(router, to: contact.id)
    }

    // MARK: Unlocked

    @Test(
        "In a trial or with the unlock, Caught up and Snooze from a notification write as before",
        arguments: RepositoryContractBackend.allCases
    )
    func trialAndLifetimeNotificationActionsWriteAsBefore(backend: RepositoryContractBackend) async throws {
        for scenario in [DebugBilling.Scenario.trial, .lifetime] {
            let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(scenario))
            let store = try #require(harness.launch.entitlement)
            try await Self.expectActionsWrite(harness)
            #expect(!store.isPaywallPresented)
        }
    }

    @Test(
        "With no billing, Caught up and Snooze from a notification write",
        arguments: RepositoryContractBackend.allCases
    )
    func noBillingNotificationActionsWrite(backend: RepositoryContractBackend) async throws {
        let harness = try await Self.readyHarness(backend: backend, billing: nil)
        #expect(harness.launch.entitlement == nil)
        try await Self.expectActionsWrite(harness)
    }

    // The profile fails only after launch: a launch whose own profile read
    // fails goes to `.failed`, and the handler would drop the action there.
    @Test(
        "A failed entitlement read leaves the tier unknown, and an unknown tier never locks",
        arguments: RepositoryContractBackend.allCases
    )
    func failedEntitlementReadNeverLocks(backend: RepositoryContractBackend) async throws {
        let profile = ScriptedProfileRepository(trialStartedAt: nil)
        let harness = try await Self.readyHarness(backend: backend, billing: Self.billing(.ended), profile: profile)
        let store = try #require(harness.launch.entitlement)
        await profile.setFails(true)

        try await Self.expectActionsWrite(harness)
        #expect(store.tier == nil)
        #expect(!store.isPaywallPresented)
    }

    @Test(
        "After an unlock arrives as a transaction update, the next Caught up writes",
        arguments: RepositoryContractBackend.allCases
    )
    func unlockLetsTheNextActionWrite(backend: RepositoryContractBackend) async throws {
        let billing = Self.billing(.ended)
        let harness = try await Self.readyHarness(backend: backend, billing: billing)
        let store = try #require(harness.launch.entitlement)
        // The tab root starts the store, which starts the update listener.
        await store.start()
        let contact = try await Helpers.seed(harness, id: 766, suffix: "unlock")
        await harness.launch.handleNotificationAction(.caughtUp(contact.id), router: FondestIntentRouter())
        try await Helpers.expectUntouched(harness, contact)

        billing.owned.insert(BillingProductID.lifetime)
        billing.send()
        #expect(await pollUntil { store.tier == .lifetime })
        await harness.launch.handleNotificationAction(.caughtUp(contact.id), router: FondestIntentRouter())

        let logs = try await harness.repositories.interactions.fetchRecent(forContact: contact.id, limit: 10)
        #expect(logs.map(\.source) == [.reminderCaughtUp])
    }
}

extension NotificationActionLockTests {
    // MARK: Helpers

    static func billing(_ scenario: DebugBilling.Scenario) -> DebugBilling {
        let now = Helpers.now
        return DebugBilling(entitlement: scenario, clock: { now })
    }

    /// The same composition as `NotificationActionHandlingTests.harness`,
    /// with billing attached before `start()`, as `FondestApp.init` does.
    /// `profile` replaces the backend's profile repository, and `clock`
    /// drives the runtime and so the entitlement store.
    static func readyHarness(
        backend: RepositoryContractBackend,
        billing: (any Billing)?,
        profile: (any UserProfileRepository)? = nil,
        clock: MutableClock = MutableClock(Helpers.now)
    ) async throws -> Helpers.Harness {
        let now = Helpers.now
        let zone = Helpers.windowZone
        let backendRepositories = try backend.makeRepositories()
        let repositories = RepositoryContractRepositories(
            contacts: backendRepositories.contacts,
            groups: backendRepositories.groups,
            reminders: backendRepositories.reminders,
            interactions: backendRepositories.interactions,
            window: backendRepositories.window,
            profile: profile ?? backendRepositories.profile,
            data: backendRepositories.data
        )
        try await repositories.window.saveGlobal(ReminderWindow.defaultV1(timezone: zone))
        let environment = AppEnvironment(
            contacts: repositories.contacts,
            groups: repositories.groups,
            reminders: repositories.reminders,
            interactions: repositories.interactions,
            window: repositories.window,
            profile: repositories.profile
        )
        try await environment.profile.save(
            UserProfile(
                onboardingCompletedAt: now,
                entitlementTier: .trial,
                entitlementRefreshedAt: now,
                trialStartedAt: now
            )
        )
        var userCalendar = Calendar(identifier: .gregorian)
        userCalendar.timeZone = zone
        let runtime = AppRuntime(
            environment: environment,
            window: ReminderWindow.defaultV1(timezone: zone),
            userCalendar: userCalendar,
            clock: { clock.now() },
            occasions: { _ in [] },
            notifications: nil
        )
        let fake = DebugNotificationScheduling()
        let launch = AppLaunchCoordinator(
            dependencies: .init(
                makeRuntime: { runtime },
                contactsSource: ScriptedLaunchContactsSource(status: .denied),
                clock: { clock.now() },
                notifications: fake
            )
        )
        launch.attach(billing: billing)
        await launch.start()
        #expect(launch.phase == .ready)
        return Helpers.Harness(launch: launch, fake: fake, repositories: repositories, scheduler: runtime.scheduler)
    }

    static func expectRouted(_ router: FondestIntentRouter, to contactId: UUID) {
        #expect(router.request?.tab == .overdue)
        #expect(router.request?.contactId == contactId)
    }

    /// Caught up logs one interaction and Snooze sets a snooze date.
    static func expectActionsWrite(_ harness: Helpers.Harness) async throws {
        let caughtUp = try await Helpers.seed(harness, id: 770, suffix: "writes-caught-up")
        let snoozed = try await Helpers.seed(harness, id: 771, suffix: "writes-snooze")

        await harness.launch.handleNotificationAction(.caughtUp(caughtUp.id), router: FondestIntentRouter())
        await harness.launch.handleNotificationAction(.snooze(snoozed.id), router: FondestIntentRouter())

        let logs = try await harness.repositories.interactions.fetchRecent(forContact: caughtUp.id, limit: 10)
        #expect(logs.map(\.source) == [.reminderCaughtUp])
        #expect(try await harness.scheduler.pendingSnoozeDate(contactId: snoozed.id) != nil)
    }
}
