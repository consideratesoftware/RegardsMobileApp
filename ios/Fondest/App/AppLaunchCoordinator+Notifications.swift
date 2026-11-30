import Foundation

/// Notification actions (TF-06, ARCHITECTURE.md §9 re-evaluation triggers):
/// Caught up and Snooze 1 week tapped on a delivered cadence notification.
/// Split from `AppLaunchCoordinator.swift` to keep that file's primary type
/// body under the lint length limit, the same reason as the other two splits.
///
/// Runs on the main actor with the rest of the coordinator. The adapter's
/// delegate decodes the system response into a `Sendable`
/// `NotificationAction` before anything crosses an isolation boundary, so
/// nothing non-`Sendable` reaches this file.
extension AppLaunchCoordinator {
    /// The seam Settings and the action consumer use: `notificationSeam`,
    /// with a scheduling pass after a grant made in the app (§9 triggers).
    /// iOS refused the adds made before the grant, so without this pass a
    /// row that comes due before the next foreground would get no
    /// notification and then be marked fired.
    var notifications: (any NotificationScheduling)? {
        notificationSeam.map { seam in
            NotificationGrantPassSeam(base: seam) { [weak self] in
                await self?.runSchedulingPassAfterGrant()
            }
        }
    }

    /// Same guard as the foreground trigger: only the tab root has a pass to run.
    private func runSchedulingPassAfterGrant() async {
        guard phase == .ready, let runtime else { return }
        await runSchedulingPass(runtime: runtime)
    }

    /// Starts the single consumer of `notifications.actions`. `start()` calls
    /// this on every exit, once `phase` is decided (`.ready`, `.onboarding`,
    /// or `.failed`), so an action that launched the app (buffered in the
    /// stream until now) is judged against the real phase and never held
    /// across a failed launch. Idempotent: `retry()` reaches this again. A
    /// second iterator wouldn't trap; it would split actions between two tasks
    /// that run concurrently.
    func beginConsumingNotificationActions() {
        guard notificationActionTask == nil, let notifications else { return }
        let actions = notifications.actions
        notificationActionTask = Task { [weak self] in
            for await action in actions {
                guard let self else { return }
                await self.handleNotificationAction(action)
            }
        }
    }

    /// Applies one action. Dropped unless the tab root is showing: with no
    /// runtime (the launch-failure screen, or mid-`retry()`) no write could
    /// succeed, and during onboarding the user hasn't finished setting up.
    ///
    /// Known gap (PR22, closed by R10 in TF-07): Overdue and Upcoming don't
    /// observe `ScheduledReminder`, so a Snooze from a notification shows on
    /// their next `load()` rather than immediately.
    func handleNotificationAction(
        _ action: NotificationAction,
        router: FondestIntentRouter = .shared
    ) async {
        // Counts every exit, dropped and ineligible included, after the
        // action's writes have finished.
        defer { recordHandledNotificationAction() }
        guard phase == .ready, let runtime else {
            Self.notificationLog.info("dropped a notification action: the app isn't ready")
            return
        }
        // While locked, Caught up and Snooze route like a tap and write nothing.
        let action = await lockedActionOpensInstead(action)
        switch action {
        case .opened(let contactId):
            // Routing only; a tap writes nothing. An archived or missing
            // contact has no detail to show, so it lands on the Overdue root.
            var target: UUID?
            if let contactId {
                do {
                    target = try await runtime.environment.contacts.fetch(id: contactId)
                        .flatMap { $0.isActive ? $0.id : nil }
                } catch {
                    Self.notificationLog.error("Open from a notification failed to load: \(error, privacy: .private)")
                }
            }
            if let target {
                router.submit(.overdue, contactId: target)
            } else {
                router.submit(.overdue)
            }
        case .caughtUp(let contactId):
            do {
                // The pass checks eligibility itself, on the read its writes
                // use, and returns false rather than writing for a contact
                // the notification outlived.
                let logged = try await runtime.scheduler.recordInteraction(
                    contactId: contactId,
                    .caughtUpFromNotification
                )
                if !logged {
                    Self.notificationLog.info("ignored Caught up from a notification for an ineligible contact")
                }
            } catch {
                Self.notificationLog.error("Caught up from a notification failed: \(error, privacy: .private)")
            }
        case .snooze(let contactId):
            do {
                // `snooze` checks tracked, cadence, and active itself and
                // returns false rather than writing for anyone else.
                let wrote = try await runtime.scheduler.snooze(contactId: contactId)
                if !wrote {
                    Self.notificationLog.info("ignored Snooze from a notification for an ineligible contact")
                }
            } catch {
                Self.notificationLog.error("Snooze from a notification failed: \(error, privacy: .private)")
            }
        }
    }

    private static let notificationLog = FondestLogger.feature("AppLaunchCoordinator")
}

/// Forwards every member to `base`. `requestAuthorization()` also runs
/// `onGrant` when the request returns true, before returning. `actions` is
/// `base`'s own stream, so it still has one consumer.
struct NotificationGrantPassSeam: NotificationScheduling {
    let base: any NotificationScheduling
    let onGrant: @Sendable () async -> Void

    var actions: AsyncStream<NotificationAction> { base.actions }

    func requestAuthorization() async throws -> Bool {
        let granted = try await base.requestAuthorization()
        if granted { await onGrant() }
        return granted
    }

    func authorizationStatus() async -> NotificationAuthorizationStatus {
        await base.authorizationStatus()
    }

    func pendingRequests() async -> [ReminderNotificationRequest] {
        await base.pendingRequests()
    }

    func schedule(_ request: ReminderNotificationRequest) async throws {
        try await base.schedule(request)
    }

    func cancel(identifiers: [String]) async {
        await base.cancel(identifiers: identifiers)
    }

    func removeAll() async {
        await base.removeAll()
    }
}
