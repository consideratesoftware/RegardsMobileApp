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

    /// Caught up, Snooze, Log other and the 2 Change buttons each open the paywall,
    /// and none opens its sheet or editor.
    @MainActor
    func testLockedContactDetailWritesOpenPaywall() {
        let app = launchToContactDetailFromContacts(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        let detail = app.descendants(matching: .any)["screen.contact-detail"]
        let controls = [
            ("contact-detail.caught-up", "Caught up. Unlock to change."),
            ("contact-detail.snooze", "Snooze 1 week. Unlock to change."),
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

    /// The form stays open for typing. Save says "Unlock to change.", opens
    /// the paywall over the form, and Not now leaves the typed text in place.
    @MainActor
    func testLockedEditContactSaveOpensPaywallAndKeepsTyping() {
        let app = openEditContact(environment: Self.endedEnvironment)
        let banner = waitForBanner(in: app)
        XCTAssertGreaterThanOrEqual(app.navigationBars.firstMatch.frame.minY, banner.frame.maxY,
                                    "The banner must not cover a pushed screen's navigation bar.")
        assertEditForm(in: app, firstName: "Leia")
        let first = app.textFields["edit-contact.field-first"]
        replaceText(in: first, with: "Bail")

        let save = app.navigationBars.buttons["edit-contact.save"]
        XCTAssertTrue(waitUntilLiveAndHittable(save, timeout: 10), "A changed form should offer Save.")
        XCTAssertEqual(save.label, "Save. Unlock to change.")
        assertPaywallOpens(from: save, in: app, "A locked Save should open the paywall.")
        closePaywall(in: app)

        XCTAssertTrue(app.descendants(matching: .any)["screen.edit-contact"].exists,
                      "A locked Save must keep the form open.")
        XCTAssertEqual(first.value as? String, "Bail", "A locked Save must keep the typed text.")
    }

    /// Buying from a locked Caught up's paywall unlocks the open screen: the
    /// banner goes, the swipe label drops "Unlock to change." and Caught up
    /// writes.
    @MainActor
    func testLockedCaughtUpUnlocksWithoutRelaunch() {
        let app = launchToOverdue(extraLaunchEnvironment: Self.endedEnvironment)
        let banner = waitForBanner(in: app)
        let (row, name) = firstOverdueRow(in: app)

        revealLeadingSwipeAction(on: row)
        let locked = app.buttons.element(matching: NSPredicate(
            format: "label == %@", "Mark \(name) caught up. Unlock to change."
        ))
        XCTAssertTrue(waitUntilLiveAndHittable(locked, timeout: 5), "Swiping right should reveal the locked Caught up.")
        assertPaywallOpens(from: locked, in: app, "A locked Caught up should open the paywall.")
        let unlock = app.buttons["paywall.unlock"]
        expectation(for: NSPredicate(format: "label == %@", "Unlock for $4.99"), evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        unlock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.paywall"].waitForNonExistence(timeout: 10),
                      "A purchase should close the paywall.")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "Lifetime access removes the banner.")

        let unlockedRow = firstOverdueRow(in: app).row
        revealLeadingSwipeAction(on: unlockedRow)
        let caughtUp = app.buttons.element(matching: NSPredicate(format: "label == %@", "Mark \(name) caught up"))
        XCTAssertTrue(waitUntilLiveAndHittable(caughtUp, timeout: 5),
                      "The unlocked swipe should read Mark \(name) caught up.")
        activate(caughtUp, attempt: 0)
        let gone = NSPredicate { _, _ in
            !app.descendants(matching: .any).matching(identifier: "overdue.row").allElementsBoundByIndex
                .contains { $0.label.hasPrefix(name) }
        }
        expectation(for: gone, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
    }

    /// A cadence row's Caught up swipe shows the lock label, opens the paywall
    /// and leaves the row in Upcoming.
    @MainActor
    func testLockedUpcomingCaughtUpOpensPaywall() {
        let app = launchToOverdue(extraLaunchEnvironment: Self.endedEnvironment)
        _ = waitForBanner(in: app)
        navigateToTab(named: "Upcoming", from: "screen.overdue", to: "screen.upcoming", in: app)
        let first = app.descendants(matching: .any)["upcoming.row"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let rows = app.descendants(matching: .any).matching(identifier: "upcoming.row").allElementsBoundByIndex
        guard let cadenceRow = rows.first(where: { !$0.label.contains(",") }) else {
            XCTFail("Expected at least one cadence row in the Upcoming fixture.")
            return
        }
        let name = cadenceRow.label.components(separatedBy: " at ").first ?? cadenceRow.label

        revealLeadingSwipeAction(on: cadenceRow)
        let label = "Mark \(name) caught up. Unlock to change."
        let caughtUp = app.buttons.element(matching: NSPredicate(format: "label == %@", label))
        XCTAssertTrue(waitUntilLiveAndHittable(caughtUp, timeout: 5), "Swiping right should reveal \(label)")
        assertPaywallOpens(from: caughtUp, in: app, "A locked Upcoming Caught up should open the paywall.")
        closePaywall(in: app)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "upcoming.row").allElementsBoundByIndex
                .contains { $0.label.hasPrefix(name) },
            "A locked Caught up must keep \(name) in Upcoming."
        )
    }

    /// The paywall tells a locked user the app is read-only and why.
    @MainActor
    func testLockedPaywallSaysChangesNeedTheUnlock() {
        let app = launchToOverdue(extraLaunchEnvironment: Self.endedEnvironment)
        let banner = waitForBanner(in: app)
        assertPaywallOpens(from: banner, in: app, "The banner should open the paywall.")
        XCTAssertTrue(
            app.staticTexts["After the trial, you can still see everything. Changes need the unlock."].exists,
            "The paywall should say changes need the unlock."
        )
    }
}
