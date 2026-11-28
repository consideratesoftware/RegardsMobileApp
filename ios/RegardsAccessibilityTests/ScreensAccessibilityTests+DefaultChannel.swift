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
}
