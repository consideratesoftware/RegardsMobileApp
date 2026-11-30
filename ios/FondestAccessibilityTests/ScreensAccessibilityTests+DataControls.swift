import XCTest

/// TF-15: Settings' Your data card. The mock launch has Export only (its
/// onboarding has nothing to run, so Delete everything is hidden). Delete
/// runs on the first-launch fixture, whose database is in memory. The UI
/// test target can't import the app module, so the identifiers and copy
/// repeat the ones the rows set.
extension ScreensAccessibilityTests {
    private static let exportID = "settings.export-data"
    private static let deleteID = "settings.delete-everything"

    /// Scrolls Settings until `element` sits above the tab bar.
    @MainActor
    private func scrollSettings(to element: XCUIElement, in app: XCUIApplication) {
        let settings = app.descendants(matching: .any)["screen.settings"]
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) should exist in Settings.")
        for _ in 0..<6 {
            let tabBar = app.tabBars.firstMatch
            let coveredFrom = tabBar.exists ? tabBar.frame.minY : app.frame.maxY
            if element.isHittable, element.frame.maxY < coveredFrom { return }
            settings.swipeUp()
        }
    }

    @MainActor
    private func openDeleteAlert(in app: XCUIApplication) -> XCUIElement {
        let delete = app.buttons[Self.deleteID]
        scrollSettings(to: delete, in: app)
        XCTAssertEqual(delete.label, "Delete everything")
        delete.tap()
        let alert = app.alerts["Delete everything?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Delete everything should ask first.")
        return alert
    }

    @MainActor
    func testSettingsDataRowsAudit() throws {
        let app = launchToSettings()
        let export = app.buttons[Self.exportID]
        scrollSettings(to: export, in: app)
        XCTAssertEqual(export.label, "Export my data")
        XCTAssertFalse(app.descendants(matching: .any)[Self.deleteID].exists,
                       "The mock launch can't run onboarding, so it shows no Delete everything.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testDeleteEverythingReturnsToOnboarding() {
        let app = launchDeniedToSettings()
        let alert = openDeleteAlert(in: app)
        alert.buttons["Delete everything"].tap()

        let getStarted = app.buttons["onboarding.get-started"]
        XCTAssertTrue(getStarted.waitForExistence(timeout: 10), "A delete should return to the first setup screen.")
        XCTAssertFalse(app.descendants(matching: .any)["screen.settings"].exists)
    }

    @MainActor
    func testDeleteCancelKeepsSettings() {
        let app = launchDeniedToSettings()
        let alert = openDeleteAlert(in: app)
        alert.buttons["Cancel"].tap()

        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["screen.settings"].exists, "Cancel should keep Settings.")
        XCTAssertTrue(app.buttons[Self.deleteID].exists)
        XCTAssertFalse(app.buttons["onboarding.get-started"].exists)
    }

    /// An ended trial locks setup editors, never Export or Delete everything.
    /// The entitlement card says the trial ended and offers Unlock.
    @MainActor
    func testLockedSettingsKeepsExportAndDelete() {
        let app = launchDeniedToSettings(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        let status = app.descendants(matching: .any)["settings.lifetime-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), "The entitlement card should show its status.")
        XCTAssertEqual(status.label, "Free trial ended")
        XCTAssertTrue(app.buttons["settings.unlock"].exists, "An ended trial should offer Unlock.")
        XCTAssertEqual(app.buttons["settings.reminder-windows"].label, "Reminder windows. Unlock to change.")

        let export = app.buttons[Self.exportID]
        scrollSettings(to: export, in: app)
        XCTAssertEqual(export.label, "Export my data")
        let delete = app.buttons[Self.deleteID]
        XCTAssertEqual(delete.label, "Delete everything")

        delete.tap()
        XCTAssertTrue(app.alerts["Delete everything?"].waitForExistence(timeout: 5),
                      "A locked Delete everything should still ask, with no paywall.")
        XCTAssertFalse(app.descendants(matching: .any)["screen.paywall"].exists)
        app.alerts["Delete everything?"].buttons["Cancel"].tap()
    }

    @MainActor
    func testExportOpensTheShareSheet() {
        let app = launchToSettings()
        let export = app.buttons[Self.exportID]
        scrollSettings(to: export, in: app)
        export.tap()

        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Export should open the share sheet.")
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 2) {
            close.tap()
        } else {
            sheet.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "The share sheet should close.")
        XCTAssertTrue(app.descendants(matching: .any)["screen.settings"].exists, "Settings should be back.")
        XCTAssertTrue(export.isEnabled, "Export should be ready again.")
    }
}
