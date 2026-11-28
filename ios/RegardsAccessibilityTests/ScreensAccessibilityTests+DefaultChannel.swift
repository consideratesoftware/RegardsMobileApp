import XCTest

/// The Settings "Default channel" picker (TF-08 slice 4, R58). The mock launch
/// composes the store, so the row is there. The UI test target can't import
/// the app module, so the identifier repeats the one the row sets.
extension ScreensAccessibilityTests {
    @MainActor
    func testSettingsDefaultChannelPickerChanges() throws {
        let app = launchToSettings()
        let picker = app.descendants(matching: .any)["settings.default-channel"]
        if !picker.waitForExistence(timeout: 10) { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Settings should show the Default channel picker.")

        // The menu picker speaks its title and current choice as one label.
        XCTAssertEqual(picker.label, "Default channel, Text")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        picker.tap()
        let call = app.buttons["Call"]
        XCTAssertTrue(call.waitForExistence(timeout: 5), "The menu should offer Call.")
        call.tap()

        let changed = NSPredicate(format: "label == %@", "Default channel, Call")
        expectation(for: changed, evaluatedWith: picker)
        waitForExpectations(timeout: 10)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// The Contact Detail Open button does something (TF-08): with the `fails`
    /// stub, a tap shows the channel alert and OK dismisses it, leaving the
    /// contact on screen.
    @MainActor
    func testContactDetailOpenChannelFailureShowsAlert() throws {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_DEEP_LINKS": "fails"])
        openContactDetail(named: "Leia Organa", fromTabIdentifier: "screen.overdue", in: app)
        let open = app.buttons["contact-detail.open-channel"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        let okButton = app.buttons["OK"]
        for attempt in 0..<3 {
            guard waitUntilLiveAndHittable(open) else { continue }
            activate(open, attempt: attempt)
            if okButton.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(okButton.exists, "A failed open from Contact Detail should show the channel alert.")
        XCTAssertTrue(app.alerts.firstMatch.label.hasPrefix("Couldn't "))
        activate(okButton, attempt: 0)
        XCTAssertTrue(okButton.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["screen.contact-detail"].exists)
    }
}
