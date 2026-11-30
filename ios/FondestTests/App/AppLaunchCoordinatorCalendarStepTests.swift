import Foundation
import Testing
@testable import Fondest

/// TF-12: the onboarding Calendar pre-prompt (§10 item 8, §14 PR30). It shows
/// after the starter step (or the notification step) only when a Calendar
/// source exists and its permission is undecided. Every answer completes
/// onboarding, as the notification step does.
extension AppLaunchCoordinatorTests {
    private func calendarCoordinator(
        environment: AppEnvironment,
        calendar: FakeCalendarSource?,
        notifications: DebugNotificationScheduling? = nil
    ) -> AppLaunchCoordinator {
        let now = self.now
        let source = ScriptedLaunchContactsSource(status: .authorized, contacts: [Self.systemContact])
        return AppLaunchCoordinator(dependencies: .init(
            makeRuntime: {
                try await AppRuntime.makeProduction(
                    environment: environment, clock: { now },
                    occasionStore: OccasionStore(contacts: source, calendar: calendar, clock: { now }))
            },
            contactsSource: source,
            clock: { now },
            notifications: notifications,
            calendarSource: calendar))
    }

    /// Launches to the starter step and skips it.
    private func reachCalendarStep(
        _ calendar: FakeCalendarSource?
    ) async throws -> (AppLaunchCoordinator, AppEnvironment) {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let launch = calendarCoordinator(environment: environment, calendar: calendar)
        await launch.start()
        #expect(launch.onboardingStep == .starter)
        await launch.finishStarterStep()
        return (launch, environment)
    }

    @Test("Each answer to the Calendar step completes onboarding", arguments: [
        (true, FakeCalendarSource.RequestOutcome.grant, CalendarAuthorizationStatus.fullAccess),
        (true, .deny, .denied),
        (true, .fail, .notDetermined),
        (false, .grant, .notDetermined),
    ])
    func everyCalendarAnswerCompletesOnboarding(
        turnOn: Bool,
        outcome: FakeCalendarSource.RequestOutcome,
        expected: CalendarAuthorizationStatus
    ) async throws {
        let calendar = FakeCalendarSource(status: .notDetermined, requestOutcome: outcome)
        let (launch, environment) = try await reachCalendarStep(calendar)
        #expect(launch.onboardingStep == .calendar)
        #expect(launch.phase == .onboarding)

        await launch.answerCalendarStep(turnOn: turnOn)

        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
        // Only the allow button raises the prompt, once. Not now never does.
        #expect(await calendar.requestCount == (turnOn ? 1 : 0))
        #expect(await calendar.currentAuthorization() == expected)
    }

    @Test("A decided Calendar permission skips the step", arguments: [
        CalendarAuthorizationStatus.denied, .restricted, .writeOnly, .fullAccess,
    ])
    func decidedCalendarSkipsTheStep(status: CalendarAuthorizationStatus) async throws {
        let calendar = FakeCalendarSource(status: status)
        let (launch, environment) = try await reachCalendarStep(calendar)

        #expect(launch.phase == .ready)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == now)
        #expect(await calendar.requestCount == 0)
    }

    @Test("A launch without a Calendar source skips the step")
    func noCalendarSourceSkipsTheStep() async throws {
        let (launch, _) = try await reachCalendarStep(nil)

        #expect(launch.phase == .ready)
    }

    @Test("The Calendar step follows the notification step")
    func calendarStepFollowsTheNotificationStep() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let now = self.now
        let notifications = DebugNotificationScheduling(status: .notDetermined, clock: { now })
        let calendar = FakeCalendarSource(status: .notDetermined)
        let launch = calendarCoordinator(environment: environment, calendar: calendar, notifications: notifications)
        await launch.start()
        for contact in try await environment.contacts.fetchAll() {
            #expect(try await environment.contacts.updateTracking(id: contact.id, cadenceDays: 14))
        }
        await launch.finishStarterStep()
        #expect(launch.onboardingStep == .notifications(starterNames: ["Leia"]))

        await launch.answerNotificationStep(turnOn: false)

        #expect(launch.onboardingStep == .calendar)
        #expect(launch.phase == .onboarding)
        #expect(try await environment.profile.fetch().onboardingCompletedAt == nil)
    }

    /// Completion's pass refreshes occasions first, so a Calendar-only
    /// birthday is a row as soon as the step is answered. Fails if the grant
    /// came after completion's refresh, or if the step raised no prompt.
    @Test("A grant in the Calendar step gives a Calendar-only birthday a row")
    func calendarGrantGivesACalendarBirthdayARow() async throws {
        let birthday = CalendarBirthday(
            contactIdentifier: Self.systemContact.identifier, title: "Leia Organa's birthday",
            monthDay: MonthDay(month: 12, day: 25))
        let calendar = FakeCalendarSource(status: .notDetermined, birthdays: [birthday])
        let (launch, environment) = try await reachCalendarStep(calendar)
        // The pass covers tracked contacts, as a starter pick would make Leia.
        for contact in try await environment.contacts.fetchAll() {
            #expect(try await environment.contacts.updateTracking(id: contact.id, cadenceDays: 14))
        }
        #expect(try await environment.reminders.fetchAllPending().isEmpty)

        await launch.answerCalendarStep(turnOn: true)

        let rows = try await environment.reminders.fetchAllPending().filter { $0.kind == .birthday }
        #expect(rows.count == 1)
    }
}
