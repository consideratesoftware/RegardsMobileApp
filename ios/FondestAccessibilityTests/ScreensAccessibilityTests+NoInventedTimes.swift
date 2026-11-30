import XCTest

/// Screens must not show times the app never computed. Two Overdue
/// placeholders were removed: "next digest at 6:00 pm" and "Quiet until
/// 6:00 pm". This asserts their copy stays gone. Overdue's footer and Contact
/// Detail's Next reminder row now show the persisted slot (TF-07g), and the
/// tests below pin that they show a real value.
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

    /// "Today, 6:30 pm", "Tomorrow, 9:00 am" or "Tue Dec 3, 9:00 am".
    private static let dayAndTime = #"(Today|Tomorrow|[A-Z][a-z]{2} [A-Z][a-z]{2} \d{1,2}), \d{1,2}:\d{2} (am|pm)"#

    /// Contact Detail opens Anakin, the first Contacts row. At the frozen mock
    /// clock (Sun 2026-04-19 14:00 Asia/Kolkata) he was last in touch 8 days
    /// ago on a 14-day cadence, so he is due Sat 2026-04-25 14:00. The default
    /// window opens next on Mon 2026-04-27 at 12:00 Asia/Kolkata. The screen
    /// shows that instant in the device zone, which the test runner shares
    /// with the app, so the expected text is built in that zone. The old
    /// placeholder was the literal "Today, 6:30 pm".
    @MainActor
    func testContactDetailShowsTheRealNextReminder() throws {
        let app = launchToContactDetailFromContacts()
        let value = app.staticTexts["contact-detail.detail-value-next-reminder"]

        XCTAssertTrue(value.waitForExistence(timeout: 10))
        XCTAssertEqual(value.label, try Self.expectedAnakinSlotText())
        XCTAssertNotEqual(value.label, "Today, 6:30 pm")
    }

    /// The zero-capacity seed gives Anakin a valid override whose quiet hours
    /// cover its only allowed range, so the pass writes him no row.
    @MainActor
    func testContactDetailShowsTheWindowNeverOpensBadge() throws {
        let app = launchToContactDetailFromContacts(
            extraLaunchEnvironment: ["REGARDS_UI_TEST_ZERO_CAPACITY_CONTACT": "1"])
        let badge = app.staticTexts["contact-detail.window-never-opens"]

        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        XCTAssertEqual(badge.label, "This window never opens, so catch-up reminders can't fire.")
        XCTAssertFalse(app.staticTexts["contact-detail.detail-value-next-reminder"].exists)
    }

    @MainActor
    func testOverdueShowsTheRealNextReminderFooter() throws {
        let app = launchToOverdue()
        let footer = app.staticTexts["overdue.next-reminder"]

        XCTAssertTrue(footer.waitForExistence(timeout: 10))
        XCTAssertNotNil(
            footer.label.range(of: "^Next reminder: \(Self.dayAndTime)$", options: .regularExpression),
            "footer label was \(footer.label)")
    }

    /// Mirrors `ContactDetailViewModel.nextReminderText`'s format for a slot
    /// 7 or more days out, which needs no Today or Tomorrow branch.
    private static func expectedAnakinSlotText() throws -> String {
        var components = DateComponents()
        components.year = 2026
        components.month = 4
        components.day = 27
        components.hour = 12
        components.timeZone = TimeZone(identifier: "Asia/Kolkata")
        let slot = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: components))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "h:mm a"
        let time = formatter.string(from: slot).lowercased()
        formatter.dateFormat = "EEE MMM d"
        return "\(formatter.string(from: slot)), \(time)"
    }
}
