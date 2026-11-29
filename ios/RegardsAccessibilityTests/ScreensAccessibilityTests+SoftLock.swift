import XCTest

/// TF-14 part 2: the expired-trial soft lock is read-only. With
/// `REGARDS_UI_TEST_ENTITLEMENT=ended` every write control says "Unlock to
/// change.", opens the paywall and writes nothing. No sheet or editor opens.
extension ScreensAccessibilityTests {

    private static let endedEnvironment = ["REGARDS_UI_TEST_ENTITLEMENT": "ended"]

    /// The first Overdue row and the contact name its label starts with.
    @MainActor
    private func firstOverdueRow(in app: XCUIApplication) -> (row: XCUIElement, name: String) {
        let row = app.descendants(matching: .any).matching(identifier: "overdue.row").firstMatch
        XCTAssertTrue(waitUntilLiveAndHittable(row, timeout: 10), "Overdue should list a row.")
        return (row, String(row.label.split(separator: ",").first ?? Substring(row.label)))
    }

    @MainActor
    private func assertRowStillListed(_ name: String, in app: XCUIApplication) {
        let rows = app.descendants(matching: .any).matching(identifier: "overdue.row").allElementsBoundByIndex
        XCTAssertTrue(rows.contains { $0.label.hasPrefix(name) }, "A locked action must keep \(name) in Overdue.")
    }

    @MainActor
    func testLockedOverdueCaughtUpOpensPaywall() {
        let app = launchToOverdue(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        let (row, name) = firstOverdueRow(in: app)

        revealLeadingSwipeAction(on: row)
        let label = "Mark \(name) caught up. Unlock to change."
        let caughtUp = app.buttons.element(matching: NSPredicate(format: "label == %@", label))
        XCTAssertTrue(waitUntilLiveAndHittable(caughtUp, timeout: 5), "Swiping right should reveal \(label)")
        assertPaywallOpens(from: caughtUp, in: app, "A locked Caught up should open the paywall.")
        closePaywall(in: app)
        assertRowStillListed(name, in: app)
    }

    @MainActor
    func testLockedOverdueSnoozeOpensPaywall() {
        let app = launchToOverdue(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        let (row, name) = firstOverdueRow(in: app)

        revealTrailingSwipeAction(on: row)
        let label = "Snooze \(name) 1 week. Unlock to change."
        let snooze = app.buttons.element(matching: NSPredicate(format: "label == %@", label))
        XCTAssertTrue(waitUntilLiveAndHittable(snooze, timeout: 5), "Swiping left should reveal \(label)")
        assertPaywallOpens(from: snooze, in: app, "A locked Snooze should open the paywall.")
        closePaywall(in: app)
        assertRowStillListed(name, in: app)
    }

    /// Caught up, Log other and the 2 Change buttons each open the paywall,
    /// and none opens its sheet or editor.
    @MainActor
    func testLockedContactDetailWritesOpenPaywall() {
        let app = launchToContactDetailFromContacts(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        let detail = app.descendants(matching: .any)["screen.contact-detail"]
        let controls = [
            ("contact-detail.caught-up", "Caught up. Unlock to change."),
            ("contact-detail.log-other", "Log other. Unlock to change."),
            ("contact-detail.window-change", "Change reminder window. Unlock to change."),
            ("contact-detail.channel-change", "Change preferred channel. Unlock to change."),
        ]
        let editors = [
            "contact-detail.log-other-cancel",
            "contact-detail.channel-choice-cancel",
            "screen.reminder-windows",
        ]
        for (id, label) in controls {
            let control = app.buttons[id]
            XCTAssertTrue(control.waitForExistence(timeout: 10), "\(id) should be a button while locked.")
            for _ in 0..<6 where !control.isHittable { detail.swipeUp() }
            XCTAssertEqual(control.label, label)
            assertPaywallOpens(from: control, in: app, "\(id) should open the paywall while locked.")
            for editor in editors {
                XCTAssertFalse(app.descendants(matching: .any)[editor].exists, "\(id) must not open \(editor).")
            }
            closePaywall(in: app)
            XCTAssertTrue(detail.exists, "Contact Detail should stay open after Not now.")
        }
    }

    @MainActor
    func testLockedContactDetailPassesAudit() throws {
        let app = launchToContactDetailFromContacts(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        XCTAssertTrue(app.buttons["contact-detail.caught-up"].waitForExistence(timeout: 10))
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }
}
