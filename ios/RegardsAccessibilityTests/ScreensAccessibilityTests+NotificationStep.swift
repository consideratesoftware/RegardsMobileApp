import XCTest

/// The onboarding notification step (TF-11 slice 5). It runs on the
/// first-launch fixture with `REGARDS_UI_TEST_NOTIFICATION_STATUS` set, which
/// gives the launch a fake notification center, so no system alert can cover
/// an audit. Without that variable the step never shows. The UI test target
/// can't import the app module, so the identifiers repeat the ones the screens
/// set.
extension ScreensAccessibilityTests {
    private static let notificationStepID = "screen.onboarding-notifications"
    private static let turnOnID = "onboarding.notifications-turn-on"
    private static let notNowID = "onboarding.notifications-not-now"

    /// Fresh install, Leia picked, Done tapped: waits on the notification step.
    @MainActor
    private func launchToNotificationStep(
        dynamicTypeSize: String? = nil,
        requestOutcome: String? = nil
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("--regards-first-launch-runtime")
        app.launchEnvironment["REGARDS_UI_TEST_NOTIFICATION_STATUS"] = "notDetermined"
        if let requestOutcome {
            app.launchEnvironment["REGARDS_UI_TEST_NOTIFICATION_REQUEST_OUTCOME"] = requestOutcome
        }
        if let dynamicTypeSize {
            app.launchEnvironment["REGARDS_UI_TEST_DYNAMIC_TYPE"] = dynamicTypeSize
        }
        app.launch()
        app.reachOnboardingStarterStep()
        app.pickStarter(named: "Leia Organa")
        let done = app.buttons["starter.done"]
        XCTAssertTrue(done.isEnabled, "Done should enable once a contact is picked.")
        done.tap()
        let step = app.descendants(matching: .any)[Self.notificationStepID]
        XCTAssertTrue(step.waitForExistence(timeout: 10), "Done with a pick should show the notification step.")
        return app
    }

    /// Taps one answer, waits for the tabs, and opens Settings.
    @MainActor
    private func answerNotificationStep(_ buttonID: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons[buttonID]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let overdue = app.descendants(matching: .any)["screen.overdue"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 10), "Either answer should finish onboarding.")
        XCTAssertFalse(app.descendants(matching: .any)[Self.notificationStepID].exists)
        navigateToTab(named: "Settings", from: "screen.overdue", to: "screen.settings", in: app)
        let row = app.descendants(matching: .any)["settings.notifications"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings should show the notifications row.")
        return row
    }

    @MainActor
    func testOnboardingNotificationStepPassesAudit() throws {
        let app = launchToNotificationStep()

        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testOnboardingNotificationStepPassesAuditAtAccessibility5() throws {
        let app = launchToNotificationStep(dynamicTypeSize: "accessibility5")

        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testOnboardingNotificationStepNamesTheStarterAndHasTwoLabelledButtons() {
        let app = launchToNotificationStep()

        let message = app.staticTexts["onboarding.notifications-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("Leia"), "The step should name the starter: \(message.label)")

        let promise = NSPredicate(format: "label CONTAINS[c] 'reminder windows'")
        XCTAssertFalse(app.staticTexts.containing(promise).firstMatch.exists,
                       "Occasion reminders skip the windows, so the copy must not promise them.")

        let turnOn = app.buttons[Self.turnOnID]
        let notNow = app.buttons[Self.notNowID]
        for (button, label) in [(turnOn, "Turn on notifications"), (notNow, "Not now")] {
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.label, label)
            XCTAssertTrue(button.isEnabled)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
    }

    @MainActor
    func testOnboardingNotificationTurnOnReachesTabsAndSettingsSaysOn() {
        let app = launchToNotificationStep()

        let row = answerNotificationStep(Self.turnOnID, in: app)

        XCTAssertTrue(row.label.contains("Notifications on"), "A grant should read on: \(row.label)")
    }

    @MainActor
    func testOnboardingNotificationDenialReachesTabsAndSettingsOffersIOSSettings() {
        let app = launchToNotificationStep(requestOutcome: "deny")

        let row = answerNotificationStep(Self.turnOnID, in: app)

        XCTAssertEqual(row.label, "Notifications off. Open iOS Settings")
    }

    @MainActor
    func testOnboardingNotificationNotNowReachesTabsAndSettingsOffersTurnOn() {
        let app = launchToNotificationStep()

        let row = answerNotificationStep(Self.notNowID, in: app)

        XCTAssertTrue(row.label.contains("Turn on notifications"), "Not now should leave the ask open: \(row.label)")
    }

    @MainActor
    func testOnboardingStarterSkipWithNoPickSkipsTheNotificationStep() {
        let app = XCUIApplication()
        app.launchArguments.append("--regards-first-launch-runtime")
        app.launchEnvironment["REGARDS_UI_TEST_NOTIFICATION_STATUS"] = "notDetermined"
        app.launch()
        app.reachOnboardingStarterStep()

        navigate(
            from: "screen.starter-contacts",
            to: "screen.overdue",
            triggerDescription: "Skip for now",
            in: app
        ) {
            app.buttons["starter.skip"]
        }
        XCTAssertFalse(app.descendants(matching: .any)[Self.notificationStepID].exists)
    }
}
