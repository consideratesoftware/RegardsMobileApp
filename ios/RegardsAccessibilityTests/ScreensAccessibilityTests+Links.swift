import XCTest

/// TF-15: the rows that open addresses outside the app. No test taps them,
/// because a tap leaves the app for Safari or Mail. The UI test target can't
/// import the app module, so the identifiers repeat the ones the rows set.
extension ScreensAccessibilityTests {
    @MainActor
    func testTransparencyOpenRowsAreButtons() throws {
        let app = launchToSettings()
        navigateFromSettings(
            triggerIdentifier: "settings.transparency",
            to: "screen.transparency",
            in: app
        )
        let rows = [
            ("transparency.source", "Read the source"),
            ("transparency.build", "Rebuild the binary"),
            ("transparency.network-check", "Read the network check"),
        ]
        for (id, label) in rows {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 10), "\(id) should be a button.")
            XCTAssertEqual(button.label, label)
        }
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// No support address is set, so Contact support must not render.
    @MainActor
    func testSettingsAboutRowsWithoutSupportAddress() throws {
        let app = launchToSettings()
        let behindTheApp = app.buttons["settings.behind-the-app"]
        XCTAssertTrue(behindTheApp.waitForExistence(timeout: 10), "Behind the App should be a button.")
        XCTAssertEqual(behindTheApp.label, "Behind the App")
        XCTAssertFalse(app.descendants(matching: .any)["settings.contact-support"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["Contact support"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }
}
