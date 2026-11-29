import XCTest

/// Screens must not show times the app never computed. Two Overdue
/// placeholders were removed: "next digest at 6:00 pm" and "Quiet until
/// 6:00 pm". This asserts their copy stays gone. Overdue's footer and Contact
/// Detail's Next reminder row now show the persisted slot (TF-07g), so a real
/// time such as 6:00 pm can appear and is not checked here.
extension ScreensAccessibilityTests {

    @MainActor
    private func labels(containing text: String, in app: XCUIApplication) -> Int {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).count
    }

    @MainActor
    func testOverdueShowsNoInventedTimes() throws {
        let app = launchToOverdue()

        XCTAssertEqual(labels(containing: "next digest at", in: app), 0)
        XCTAssertEqual(labels(containing: "Quiet until", in: app), 0)
    }
}
