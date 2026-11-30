import XCTest

/// The Settings Calendar row and the onboarding Calendar step (TF-12). They
/// use the first-launch fixture with `--fondest-calendar-access=<status>`,
/// which gives the launch a fake Calendar source, so no system alert can
/// cover an audit. Without that argument the launch has no Calendar source.
/// Write-only and the request failure are covered by
/// `CalendarAccessViewModelTests`.
///
/// The UI test target can't import the app module, so the identifiers repeat
/// the ones the screens set.
extension ScreensAccessibilityTests {
    private static let calendarRowID = "settings.calendar-access"
    private static let calendarStepID = "screen.onboarding-calendar"
    private static let calendarAllowID = "onboarding.calendar-allow"
    private static let calendarNotNowID = "onboarding.calendar-not-now"

    /// Fresh install with the given Calendar status, Contacts granted, starter
    /// step skipped. Waits on the Calendar step when the status is undecided,
    /// else on the tabs.
    @MainActor
    private func launchPastStarters(calendar: String, dynamicTypeSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--fondest-first-launch-runtime", "--fondest-calendar-access=\(calendar)"]
        if let dynamicTypeSize {
            app.launchEnvironment["FONDEST_UI_TEST_DYNAMIC_TYPE"] = dynamicTypeSize
        }
        app.launch()
        app.reachOnboardingStarterStep()
        let skip = app.buttons["starter.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        let next = calendar == "not-determined" ? Self.calendarStepID : "screen.overdue"
        XCTAssertTrue(
            app.descendants(matching: .any)[next].waitForExistence(timeout: 10),
            "Skipping the starter step should show \(next)."
        )
        return app
    }

    /// Opens Settings from the tabs and returns the Calendar row.
    @MainActor
    private func calendarRow(afterTabsIn app: XCUIApplication) -> XCUIElement {
        navigateToTab(named: "Settings", from: "screen.overdue", to: "screen.settings", in: app)
        let row = app.descendants(matching: .any)[Self.calendarRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The Settings Calendar row should exist.")
        return row
    }

    @MainActor
    func testOnboardingCalendarStepPassesAudit() throws {
        let app = launchPastStarters(calendar: "not-determined")

        for (id, label) in [(Self.calendarAllowID, "Add birthdays from Calendar"), (Self.calendarNotNowID, "Not now")] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.label, label)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        // Allow must do something: here it completes onboarding with access on.
        app.buttons[Self.calendarAllowID].tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.overdue"].waitForExistence(timeout: 10))
        XCTAssertTrue(calendarRow(afterTabsIn: app).label.contains("Calendar birthdays on"))
    }

    /// Not now in onboarding leaves the ask open, so Settings offers it.
    @MainActor
    func testSettingsCalendarNotAskedOffersOneLabelledButton() throws {
        let app = launchPastStarters(calendar: "not-determined")
        app.buttons[Self.calendarNotNowID].tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.overdue"].waitForExistence(timeout: 10),
                      "Not now should finish onboarding.")
        let row = calendarRow(afterTabsIn: app)

        let button = app.buttons[Self.calendarRowID]
        XCTAssertTrue(button.exists, "Not asked offers a button.")
        XCTAssertEqual(row.label, "Add birthdays from Calendar")
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        // The button must raise the prompt; the fake grants it.
        button.tap()
        let on = NSPredicate(format: "label CONTAINS 'Calendar birthdays on'")
        expectation(for: on, evaluatedWith: app.descendants(matching: .any)[Self.calendarRowID])
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons[Self.calendarRowID].exists, "On is status text, not a control.")
    }

    @MainActor
    func testSettingsCalendarDeniedOffersIOSSettings() throws {
        let app = launchPastStarters(calendar: "denied")
        let row = calendarRow(afterTabsIn: app)

        XCTAssertEqual(row.label, "Calendar birthdays off. Open iOS Settings")
        XCTAssertTrue(app.buttons[Self.calendarRowID].exists, "Denied offers a button to iOS Settings.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        app.buttons[Self.calendarRowID].tap()
        XCTAssertTrue(
            settings.wait(for: .runningForeground, timeout: 10),
            "Open iOS Settings should bring the iOS Settings app to the foreground."
        )
        settings.terminate()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    @MainActor
    func testSettingsCalendarOnIsStatusOnly() throws {
        let app = launchPastStarters(calendar: "full")
        let row = calendarRow(afterTabsIn: app)

        XCTAssertTrue(row.label.contains("Calendar birthdays on"))
        XCTAssertFalse(app.buttons[Self.calendarRowID].exists, "On is status text, not a control.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// Restricted can't be changed here, so it is status text with one label.
    @MainActor
    func testSettingsCalendarRestrictedIsStatusOnly() throws {
        let app = launchPastStarters(calendar: "restricted")
        let row = calendarRow(afterTabsIn: app)

        XCTAssertTrue(row.label.contains("Calendar access restricted"), "Row label: \(row.label)")
        XCTAssertFalse(app.buttons[Self.calendarRowID].exists, "Restricted is status text, not a control.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testOnboardingCalendarStepPassesAuditAtAccessibility5() throws {
        let app = launchPastStarters(calendar: "not-determined", dynamicTypeSize: "accessibility5")

        XCTAssertTrue(app.buttons[Self.calendarAllowID].exists)
        XCTAssertTrue(app.buttons[Self.calendarNotNowID].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testSettingsCalendarPassesAuditAtAccessibility5() throws {
        let app = launchPastStarters(calendar: "denied", dynamicTypeSize: "accessibility5")
        _ = calendarRow(afterTabsIn: app)

        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// Pin: the mock launch has no Calendar source, so a row there would be
    /// inert. The other People row proves the screen loaded.
    @MainActor
    func testSettingsWithoutCalendarSourceHasNoCalendarRow() throws {
        let app = launchToSettings()

        XCTAssertTrue(app.descendants(matching: .any)["settings.choose-starters"].exists)
        XCTAssertFalse(app.descendants(matching: .any)[Self.calendarRowID].exists)
    }
}
