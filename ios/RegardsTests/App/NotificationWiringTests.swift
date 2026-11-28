import Foundation
import Testing
@testable import Regards

/// The runtime wiring of TF-07e slice 4: the DEBUG mock launch hands one
/// `DebugNotificationScheduling` to the runtime's pass and to the
/// coordinator, so a launch schedules real requests on it, and a grant made
/// in the app runs a pass. Production wiring (`production()` passes
/// `UserNotificationsAdapter.shared`) is checked on a device (TF-07e3 check a).
@MainActor
struct NotificationWiringTests {
    @Test("The mock launch schedules the seed occasions and one request per pending future cadence slot")
    func mockLaunchSchedulesThroughTheDebugFake() async throws {
        let launch = AppLaunchCoordinator.mockRuntimeLaunch(environment: [:])

        await launch.start()

        let runtime = try #require(launch.runtime)
        let scheduling = try #require(launch.notifications)
        let snapshot = try await runtime.environment.reminders.fetchSchedule()
        let shmi = try #require(snapshot.contacts.first { $0.systemContactRef == "sys-shmi" })
        let obiwan = try #require(snapshot.contacts.first { $0.systemContactRef == "sys-obiwan" })
        let pendingIds = Set(await scheduling.pendingRequests().map(\.identifier))
        #expect(pendingIds.contains("contact-\(shmi.id.uuidString)-birthday"))
        #expect(pendingIds.contains("contact-\(obiwan.id.uuidString)-anniversary"))

        // Each pending future cadence row is covered by exactly 1 request:
        // its own id when it is alone at its whole second, else that slot's
        // digest. The seed cast's 5 overdue contacts share Monday 12:00.
        let now = runtime.clock()
        let futureCadence = snapshot.reminders.filter {
            $0.kind == .cadence && $0.state == .pending && $0.scheduledFor > now
        }
        let bySecond = Dictionary(grouping: futureCadence) { Int($0.scheduledFor.timeIntervalSince1970.rounded(.down)) }
        #expect(!bySecond.isEmpty)
        let cadenceIds = Set(bySecond.map { second, rows in
            rows.count == 1 ? rows[0].osNotificationId : "digest-\(second)"
        })
        #expect(cadenceIds.isSubset(of: pendingIds))
        #expect(cadenceIds.contains { $0.hasPrefix("digest-") })
    }

    @Test("A mock launch with no notification seam still finishes start() and writes rows")
    func mockLaunchWithoutNotificationsSchedulesNothing() async throws {
        let launch = AppLaunchCoordinator.mockRuntimeLaunch(
            environment: ["REGARDS_UI_TEST_NOTIFICATION_STATUS": "unavailable"]
        )

        await launch.start()

        #expect(launch.phase == .ready)
        #expect(launch.notifications == nil)
        let runtime = try #require(launch.runtime)
        let snapshot = try await runtime.environment.reminders.fetchSchedule()
        #expect(snapshot.reminders.contains { $0.kind == .birthday && $0.state == .pending })
    }

    /// iOS refuses adds made before a grant, so the grant itself runs a pass.
    /// Emptying the fake first stands in for those refused adds.
    @Test("A grant made in the app runs a scheduling pass with no foreground")
    func inAppGrantRunsASchedulingPass() async throws {
        let launch = AppLaunchCoordinator.mockRuntimeLaunch(
            environment: ["REGARDS_UI_TEST_NOTIFICATION_STATUS": "notDetermined"]
        )
        await launch.start()
        let scheduling = try #require(launch.notifications)
        let scheduled = await scheduling.pendingRequests()
        #expect(!scheduled.isEmpty)
        await scheduling.cancel(identifiers: scheduled.map(\.identifier))
        #expect(await scheduling.pendingRequests().isEmpty)

        let granted = try await scheduling.requestAuthorization()

        #expect(granted)
        #expect(await scheduling.pendingRequests() == scheduled)
    }

    @Test("A grant the user refuses runs no scheduling pass")
    func refusedGrantRunsNoPass() async throws {
        let counter = PassCounter()
        let base = DebugNotificationScheduling(status: .notDetermined, requestOutcome: .deny)
        let seam = NotificationGrantPassSeam(base: base) { await counter.bump() }

        let granted = try await seam.requestAuthorization()

        #expect(!granted)
        #expect(await counter.count == 0)
        #expect(await base.authorizationStatus() == .denied)
    }

    @Test("A request that throws runs no scheduling pass and still throws")
    func failedGrantRequestRunsNoPass() async throws {
        let counter = PassCounter()
        let base = DebugNotificationScheduling(status: .notDetermined, requestOutcome: .fail)
        let seam = NotificationGrantPassSeam(base: base) { await counter.bump() }

        await #expect(throws: DebugNotificationScheduling.RequestFailed.self) {
            _ = try await seam.requestAuthorization()
        }
        #expect(await counter.count == 0)
    }

    @Test("A grant runs the pass once, and the seam forwards actions to the one consumer stream")
    func grantRunsPassOnceAndForwardsActions() async throws {
        let counter = PassCounter()
        let base = DebugNotificationScheduling(status: .notDetermined, requestOutcome: .grant)
        let seam = NotificationGrantPassSeam(base: base) { await counter.bump() }

        #expect(try await seam.requestAuthorization())
        #expect(await counter.count == 1)

        let contactId = UUID()
        base.send(.snooze(contactId))
        var iterator = seam.actions.makeAsyncIterator()
        #expect(await iterator.next() == .snooze(contactId))
    }
}

private actor PassCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}
