import Foundation
import os
import Testing
@testable import Regards

/// TF-11 slice 5: the notification step after the starter step. A coordinator
/// without a notification seam keeps the old flow, which the existing suites
/// cover unchanged.
extension AppLaunchCoordinatorTests {
    private static let han = SystemContact(
        identifier: "notification-han", givenName: "Han", familyName: "Solo",
        phoneNumbers: ["+1 555 010 2001"], emailAddresses: [])
    private static let luke = SystemContact(
        identifier: "notification-luke", givenName: "Luke", familyName: "Skywalker",
        phoneNumbers: ["+1 555 010 2002"], emailAddresses: [])

    private func notificationCoordinator(
        environment: AppEnvironment,
        notifications: DebugNotificationScheduling
    ) -> AppLaunchCoordinator {
        let now = self.now
        let source = ScriptedLaunchContactsSource(
            status: .authorized, contacts: [Self.systemContact, Self.han, Self.luke])
        return AppLaunchCoordinator(dependencies: .init(
            makeRuntime: { try await AppRuntime.makeProduction(environment: environment, clock: { now }) },
            contactsSource: source,
            clock: { now },
            notifications: notifications))
    }

    /// The production shape: the runtime's pass and the coordinator share one
    /// notification center, here a scripted one that records every call.
    private func schedulingCoordinator(
        environment: AppEnvironment,
        notifications: ScriptedNotifications
    ) -> AppLaunchCoordinator {
        let now = self.now
        let source = ScriptedLaunchContactsSource(status: .authorized, contacts: [Self.systemContact])
        return AppLaunchCoordinator(dependencies: .init(
            makeRuntime: {
                try await AppRuntime.makeProduction(
                    environment: environment, clock: { now }, notifications: notifications)
            },
            contactsSource: source,
            clock: { now },
            notifications: notifications))
    }

    /// Leia tracked at the notification step of a launch built by
    /// `schedulingCoordinator`. `syncs` counts the pending-list reads, 1 per
    /// scheduling pass, and is still 0 when this returns.
    private func reachSchedulingNotificationStep(
        _ fake: ScriptedNotifications
    ) async throws -> (AppLaunchCoordinator, AppEnvironment, OSAllocatedUnfairLock<Int>) {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let syncs = OSAllocatedUnfairLock(initialState: 0)
        await fake.setBeforePendingRead { syncs.withLock { $0 += 1 } }
        let launch = schedulingCoordinator(environment: environment, notifications: fake)
        await launch.start()
        try await track(["Leia Organa"], in: environment)
        await launch.finishStarterStep()
        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia"]))
        #expect(syncs.withLock { $0 } == 0)
        return (launch, environment, syncs)
    }

    /// The pending cadence request ids the rows call for. Leia is alone in
    /// her slot, so her row's own id.
    private func plannedRequestIds(_ environment: AppEnvironment) async throws -> [String] {
        try await environment.reminders.fetchAllPending()
            .filter { $0.kind == .cadence && $0.scheduledFor > now }
            .map(\.osNotificationId)
    }

    /// Tracks the named contacts, as the starter step's Done does.
    private func track(_ names: [String], in environment: AppEnvironment) async throws {
        for contact in try await environment.contacts.fetchAll() where names.contains(contact.displayName) {
            #expect(try await environment.contacts.updateTracking(id: contact.id, cadenceDays: 14))
        }
    }

    /// Starts at the starter step with the given people tracked, then finishes it.
    private func reachNotificationStep(
        status: NotificationAuthorizationStatus = .notDetermined,
        outcome: DebugNotificationScheduling.RequestOutcome = .grant,
        tracking names: [String] = ["Leia Organa"]
    ) async throws -> (AppLaunchCoordinator, DebugNotificationScheduling, AppEnvironment) {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let now = self.now
        let fake = DebugNotificationScheduling(status: status, requestOutcome: outcome, clock: { now })
        let launch = notificationCoordinator(environment: environment, notifications: fake)
        await launch.start()
        #expect(launch.onboardingStep == .starter)
        try await track(names, in: environment)
        await launch.finishStarterStep()
        return (launch, fake, environment)
    }

    /// Production passes the step's only launch condition, a notification
    /// seam, and nothing else turns the step off: a shipping build asks.
    @Test("A launch built like production offers the step")
    func productionShapedLaunchOffersTheNotificationStep() async throws {
        #expect(AppLaunchCoordinator.production().dependencies?.notifications != nil)
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let now = self.now
        let fake = DebugNotificationScheduling(status: .notDetermined, requestOutcome: .grant, clock: { now })
        let launch = notificationCoordinator(environment: environment, notifications: fake)
        await launch.start()
        try await track(["Leia Organa"], in: environment)
        await launch.finishStarterStep()

        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia"]))
        #expect(launch.phase == .onboarding)
        #expect(await fake.requestCount == 0)
    }

    /// The ask goes through the grant-pass seam. Its pass needs `.ready`, so
    /// the grant itself runs none; completion's `runFull()` is the 1 pass.
    @Test("A grant in onboarding schedules the starter's request once, after completion")
    func onboardingGrantSchedulesTheStarterOnce() async throws {
        let now = self.now
        let fake = ScriptedNotifications(status: .notDetermined, clock: { now })
        let (launch, environment, syncs) = try await reachSchedulingNotificationStep(fake)

        await launch.answerNotificationStep(turnOn: true)

        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
        #expect(await fake.requestCount == 1)
        #expect(syncs.withLock { $0 } == 1)
        let planned = try await plannedRequestIds(environment)
        #expect(planned.count == 1)
        #expect(await fake.scheduleCalls.map(\.identifier) == planned)
        #expect(await fake.pendingRequests().map(\.identifier) == planned)
    }

    /// iOS refuses every add after a denial. Onboarding still completes and
    /// writes the rows, and a later grant in iOS Settings is picked up by the
    /// next foreground pass.
    @Test("A denial in onboarding completes it, and a later grant schedules the starter")
    func onboardingDenialCompletesAndALaterGrantSchedules() async throws {
        let now = self.now
        let fake = ScriptedNotifications(
            status: .notDetermined, requests: [.succeeds(deciding: .denied)], clock: { now })
        await fake.setScheduleFails(true)
        let (launch, environment, syncs) = try await reachSchedulingNotificationStep(fake)

        await launch.answerNotificationStep(turnOn: true)

        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
        #expect(await fake.authorizationStatus() == .denied)
        #expect(syncs.withLock { $0 } == 1)
        let planned = try await plannedRequestIds(environment)
        #expect(planned.count == 1)
        #expect(await fake.pendingRequests().isEmpty)

        await fake.setStatus(.authorized)
        await fake.setScheduleFails(false)
        await launch.handleSceneActivation()

        #expect(await fake.pendingRequests().map(\.identifier) == planned)
    }

    /// After Not now, the Settings row asks in the app. The tabs are showing,
    /// so the grant runs a pass with no foreground.
    @Test("Not now in onboarding, then a grant from Settings runs a pass")
    func notNowThenASettingsGrantRunsAPass() async throws {
        let now = self.now
        let fake = ScriptedNotifications(status: .notDetermined, clock: { now })
        let (launch, _, syncs) = try await reachSchedulingNotificationStep(fake)
        await launch.answerNotificationStep(turnOn: false)
        #expect(syncs.withLock { $0 } == 1)

        let granted = try await #require(launch.notifications).requestAuthorization()

        #expect(granted)
        #expect(syncs.withLock { $0 } == 2)
    }

    @Test("Done with picks shows the notification step with the names and asks nothing yet")
    func starterDoneWithPicksShowsTheNotificationStep() async throws {
        let (launch, fake, environment) = try await reachNotificationStep(tracking: ["Leia Organa", "Han Solo"])

        #expect(launch.onboardingStep == .notifications(starterNames: ["Han", "Leia"]))
        #expect(launch.phase == .onboarding)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == nil)
        #expect(await fake.requestCount == 0)
    }

    /// TF-12: the step names each starter by first name (`Contact.firstName`),
    /// as the notifications will. The import fills `givenName`.
    @Test("The notification step names starters by first name")
    func notificationStepNamesStartersByFirstName() async throws {
        let (launch, _, environment) = try await reachNotificationStep(tracking: ["Leia Organa", "Luke Skywalker"])

        let tracked = try await environment.contacts.fetchTracked()
        #expect(Set(tracked.map(\.givenName)) == ["Leia", "Luke"])
        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia", "Luke"]))
    }

    @Test("No scheduling pass runs while the step shows, and one runs after the answer")
    func noPassRunsWhileTheNotificationStepShows() async throws {
        let (launch, _, environment) = try await reachNotificationStep()
        #expect(try await environment.reminders.fetchAllPending().isEmpty)

        await launch.answerNotificationStep(turnOn: true)

        let rows = try await environment.reminders.fetchAllPending().sorted { $0.id.uuidString < $1.id.uuidString }
        #expect(rows.contains { $0.kind == .cadence })
        try await #require(launch.runtime).scheduler.runFull()
        let again = try await environment.reminders.fetchAllPending().sorted { $0.id.uuidString < $1.id.uuidString }
        #expect(again == rows)
    }

    @Test("A second Done at the notification step does not complete onboarding or name untracked people")
    func secondStarterFinishAtTheNotificationStepChangesNothing() async throws {
        let (launch, fake, environment) = try await reachNotificationStep()

        await launch.finishStarterStep()

        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia"]))
        #expect(launch.phase == .onboarding)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == nil)
        #expect(await fake.requestCount == 0)
    }

    @Test("A decided permission skips the step", arguments: [NotificationAuthorizationStatus.authorized, .denied])
    func notificationStepIsSkippedWhenPermissionIsDecided(status: NotificationAuthorizationStatus) async throws {
        let (launch, fake, environment) = try await reachNotificationStep(status: status)

        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
        #expect(await fake.requestCount == 0)
    }

    @Test("Skip with nobody tracked completes without the step")
    func notificationStepIsSkippedWithNoStarter() async throws {
        let (launch, fake, _) = try await reachNotificationStep(tracking: [])

        #expect(launch.phase == .ready)
        #expect(await fake.requestCount == 0)
    }

    @Test("Turn on asks once, then every outcome reaches the tabs",
          arguments: [DebugNotificationScheduling.RequestOutcome.grant, .deny, .fail])
    func turnOnRequestsOnceThenFinishes(outcome: DebugNotificationScheduling.RequestOutcome) async throws {
        let (launch, fake, environment) = try await reachNotificationStep(outcome: outcome)

        await launch.answerNotificationStep(turnOn: true)
        await launch.answerNotificationStep(turnOn: true)

        #expect(await fake.requestCount == 1)
        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
    }

    @Test("Not now finishes without raising the iOS prompt")
    func notNowFinishesWithoutPrompting() async throws {
        let (launch, fake, _) = try await reachNotificationStep()

        await launch.answerNotificationStep(turnOn: false)

        #expect(await fake.requestCount == 0)
        #expect(await fake.authorizationStatus() == .notDetermined)
        #expect(launch.phase == .ready)
    }

    @Test("An answer is ignored off the notification step")
    func answerIsIgnoredOffTheNotificationStep() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let fake = DebugNotificationScheduling()
        let launch = notificationCoordinator(environment: environment, notifications: fake)
        await launch.start()
        #expect(launch.onboardingStep == .starter)

        await launch.answerNotificationStep(turnOn: true)

        #expect(await fake.requestCount == 0)
        #expect(launch.onboardingStep == .starter)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == nil)
    }

    @Test("A relaunch during the notification step resumes there")
    func relaunchDuringTheNotificationStepResumesThere() async throws {
        let (_, _, environment) = try await reachNotificationStep()
        let fake = DebugNotificationScheduling()
        let relaunched = notificationCoordinator(environment: environment, notifications: fake)

        await relaunched.start()

        #expect(relaunched.onboardingStep == .notifications(starterNames: ["Leia"]))
        #expect(relaunched.phase == .onboarding)
        #expect(await fake.requestCount == 0)
    }

    @Test("A relaunch after the user answered resumes at the starter step")
    func relaunchAfterTheUserAnsweredResumesAtTheStarterStep() async throws {
        let (_, _, environment) = try await reachNotificationStep()
        let fake = DebugNotificationScheduling(status: .denied)
        let relaunched = notificationCoordinator(environment: environment, notifications: fake)

        await relaunched.start()

        #expect(relaunched.onboardingStep == .starter)
        #expect(relaunched.phase == .onboarding)
    }
}

extension AppLaunchCoordinatorRecoveryTests {
    @Test("A failed completion from the notification step shows Finish setup and never asks again")
    func completionFailureFromTheNotificationStepShowsFinishSetup() async throws {
        let profile = RetryingRecoveryProfileRepository(profile: Self.startedTrialProfile, failuresRemaining: 1)
        let source = RecoveryContactsSource(status: .authorized, contacts: [Self.systemContact])
        let base = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let environment = AppEnvironment(
            contacts: base.contacts, groups: base.groups, reminders: base.reminders,
            interactions: base.interactions, window: base.window, profile: profile)
        let fake = DebugNotificationScheduling()
        let launch = AppLaunchCoordinator(dependencies: .init(
            makeRuntime: { try await AppRuntime.makeProduction(environment: environment) },
            contactsSource: source,
            clock: { Self.now },
            notifications: fake))
        await launch.start()
        let leia = try #require(try await environment.contacts.fetchAll().first)
        #expect(try await environment.contacts.updateTracking(id: leia.id, cadenceDays: 14))
        await launch.finishStarterStep()
        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia"]))

        await launch.answerNotificationStep(turnOn: false)

        #expect(launch.phase == .onboarding)
        #expect(launch.onboardingStep == .contacts)
        #expect(launch.onboardingCompletionPending)
        #expect(launch.statusMessage == Self.finishSetupFailureMessage)

        await launch.continueWithoutContacts()

        #expect(launch.phase == .ready)
        #expect(await fake.requestCount == 0)
    }
}
