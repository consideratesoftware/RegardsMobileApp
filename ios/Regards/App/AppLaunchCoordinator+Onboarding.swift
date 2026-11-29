import Foundation

/// The onboarding steps (TF-11, ARCHITECTURE.md §10.8, §14 PR29), split from
/// `AppLaunchCoordinator.swift` to keep that file under the lint length
/// limit. The stored state (`onboardingStep`, `starterAccessIsLimited`) and
/// the completion write (`finishOnboarding()`) stay in the main file: stored
/// properties can't live in an extension, and the write sets `private(set)`
/// launch state.
///
/// Flow: `.concept` → `.contacts` (the existing pre-prompt and import) →
/// `.starter` (pick up to 3 people) → `.notifications` (only when someone is
/// tracked and notification permission is undecided) → `.calendar` (only when
/// a Calendar source exists and its permission is undecided) →
/// `onboardingCompletedAt`, written last.
/// Denying Contacts, or continuing after a failed import, completes from
/// `.contacts` and skips the starter and Calendar steps, since there is no one
/// to pick and no contact a Calendar birthday could match.
extension AppLaunchCoordinator {
    enum OnboardingStep: Equatable {
        /// "Who have you been meaning to call?" A fresh install starts here.
        case concept
        /// The Contacts pre-prompt, the import, and its recovery messages.
        case contacts
        /// Pick up to 3 imported contacts to keep in touch with.
        case starter
        /// The ask for notification permission, named after the starters.
        /// Names are sorted display names.
        case notifications(starterNames: [String])
        /// The Calendar pre-prompt (§10 item 8, §14 PR30).
        case calendar

        /// The steps that end onboarding with the completion write.
        var completesOnboarding: Bool {
            switch self {
            case .starter, .notifications, .calendar: return true
            case .concept, .contacts: return false
            }
        }
    }

    /// "Get started" on the concept screen. No `onboardingActionGeneration`
    /// bump: nothing on the concept screen competes with launch work, and an
    /// authorized launch that is already importing should keep going.
    func showContactsStep() {
        guard phase == .onboarding, onboardingStep == .concept else { return }
        onboardingStep = .contacts
    }

    /// Called after a successful import, from launch or from the permission
    /// tap. Onboarding stays incomplete until the last step finishes. A
    /// relaunch after the starter save lands on the notification step again
    /// while permission is undecided.
    func advanceAfterImport() async {
        if let names = await notificationStepStarterNames() {
            onboardingStep = .notifications(starterNames: names)
        } else {
            onboardingStep = .starter
        }
    }

    /// The starter step's Done and Skip. Shows the notification step when
    /// `notificationStepStarterNames()` says so, else the Calendar step when
    /// `calendarStepShows()` says so, else completes onboarding.
    func finishStarterStep() async {
        guard phase == .onboarding, onboardingStep == .starter, !isImporting else { return }
        let names = await notificationStepStarterNames()
        let showsCalendar = names == nil ? await calendarStepShows() : false
        // The user or a second call may have moved on during the reads.
        guard phase == .onboarding, onboardingStep == .starter, !isImporting else { return }
        if let names {
            onboardingStep = .notifications(starterNames: names)
        } else if showsCalendar {
            onboardingStep = .calendar
        } else {
            await finishOnboarding()
        }
    }

    /// "Turn on notifications" or "Not now". Every outcome completes
    /// onboarding: a grant, a denial, a failed request and Not now. Only
    /// turning on raises the iOS prompt, once. The ask goes through the
    /// grant-pass seam, whose pass needs `.ready`, so a grant here runs no
    /// pass: completion's `runFull()` is the one pass that schedules the
    /// starters, after the user answers. The Calendar step comes next when
    /// `calendarStepShows()` says so.
    func answerNotificationStep(turnOn: Bool) async {
        guard phase == .onboarding, case .notifications = onboardingStep, !isImporting else { return }
        if turnOn, let notifications {
            do {
                _ = try await notifications.requestAuthorization()
            } catch {
                let errorType = String(describing: type(of: error))
                Self.notificationStepLog.error(
                    "notification request failed: \(errorType, privacy: .public)"
                )
            }
        }
        if await calendarStepShows() {
            guard phase == .onboarding, case .notifications = onboardingStep else { return }
            onboardingStep = .calendar
        } else {
            await finishOnboarding()
        }
    }

    /// "Add birthdays from Calendar" or "Not now". Every outcome completes
    /// onboarding, as the notification step does: a grant, a denial, a failed
    /// request and Not now. Only the first raises the iOS prompt. Completion's
    /// pass refreshes occasions first, so a grant's birthdays show at once.
    func answerCalendarStep(turnOn: Bool) async {
        guard phase == .onboarding, onboardingStep == .calendar, !isImporting else { return }
        if turnOn, let source = dependencies?.calendarSource {
            do {
                _ = try await source.requestAccess()
            } catch {
                let errorType = String(describing: type(of: error))
                Self.notificationStepLog.error("calendar request failed: \(errorType, privacy: .public)")
            }
        }
        await finishOnboarding()
    }

    /// True when the Calendar step should show: a Calendar source exists and
    /// its permission is undecided. The prompt is the only thing it offers.
    func calendarStepShows() async -> Bool {
        guard let source = dependencies?.calendarSource else { return false }
        return await source.currentAuthorization() == .notDetermined
    }

    /// The sorted first names of the tracked contacts when the notification
    /// step should show: a notification seam exists, permission is undecided,
    /// and at least 1 contact is tracked. Nil otherwise, and on a read error.
    func notificationStepStarterNames() async -> [String]? {
        guard let notifications, let runtime else { return nil }
        guard await notifications.authorizationStatus() == .notDetermined else { return nil }
        guard let tracked = try? await runtime.environment.contacts.fetchTracked(),
              !tracked.isEmpty else { return nil }
        return tracked.map(\.firstName)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static let notificationStepLog = RegardsLogger.feature("AppLaunchCoordinator")

    /// State for the Settings Contacts access row (R14's re-entry clause).
    /// Nil without a Contacts source (the DEBUG mock runtime), which hides the
    /// row. After a grant the row imports through the foreground reconcile.
    func makeContactsAccessViewModel() -> ContactsAccessViewModel? {
        guard let source = dependencies?.contactsSource else { return nil }
        return ContactsAccessViewModel(source: source, reconcile: { [weak self] in
            await self?.handleSceneActivation()
        })
    }

    /// State for the Settings Calendar row. Nil without a Calendar source,
    /// which hides the row. After a grant the row runs the foreground path,
    /// which refreshes occasions and then runs the pass.
    func makeCalendarAccessViewModel() -> CalendarAccessViewModel? {
        guard let source = dependencies?.calendarSource else { return nil }
        return CalendarAccessViewModel(source: source, onGrant: { [weak self] in
            await self?.handleSceneActivation()
        })
    }
}
