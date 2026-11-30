import XCTest

// Virtual merges on Contacts and Contact Detail (TF-10, §10 items 3 and 4).
// `FONDEST_UI_TEST_MERGED_FIXTURE` merges the duplicate Luke card into
// Luke's group, so both Luke rows carry the "merged" tag.
extension ScreensAccessibilityTests {
    @MainActor
    private func launchToMergedContacts() -> (XCUIApplication, XCUIElementQuery) {
        let app = launchToOverdue(extraLaunchEnvironment: ["FONDEST_UI_TEST_MERGED_FIXTURE": "1"])
        navigateToTab(named: "Contacts", from: "screen.overdue", to: "screen.contacts", in: app)
        // Wait on the plain row id, not a label predicate (docs/accessibility.md
        // flake rule 1). The labels are read after the row shows.
        let row = app.buttons["contacts.merged-row"]
        if !row.waitForExistence(timeout: 10) {
            app.descendants(matching: .any)["screen.contacts"].swipeUp()
            XCTAssertTrue(row.waitForExistence(timeout: 10), "A merged Luke row should show.")
        }
        let merged = app.buttons.matching(identifier: "contacts.merged-row")
        XCTAssertTrue(waitUntilLiveAndHittable(merged.firstMatch))
        return (app, merged)
    }

    @MainActor
    func testMergedContactRowSaysMerged() {
        let (app, merged) = launchToMergedContacts()
        XCTAssertEqual(merged.count, 2, "Both Luke cards keep their own row, each tagged.")
        for row in merged.allElementsBoundByIndex {
            XCTAssertTrue(row.label.hasPrefix("Luke Skywalker"))
            XCTAssertTrue(row.label.contains(", merged"))
        }
        // The mock Leia group's other card is archived, so Leia has no tag.
        let leia = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Leia Organa")).firstMatch
        XCTAssertTrue(leia.exists)
        XCTAssertFalse(leia.label.contains("merged"))
    }

    @MainActor
    func testMergedContactDetailPassesAudit() throws {
        let (app, merged) = launchToMergedContacts()
        let detail = app.descendants(matching: .any)["screen.contact-detail"]
        for attempt in 0..<3 where !detail.exists {
            activate(merged.firstMatch, attempt: attempt)
            _ = detail.waitForExistence(timeout: 10)
        }
        let mergedLine = app.staticTexts["contact-detail.merged-with"]
        XCTAssertTrue(mergedLine.waitForExistence(timeout: 10))
        XCTAssertEqual(mergedLine.label, "Merged with Luke Skywalker")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        // Edit asks which card. Cancel closes the choice with no editor.
        let cancel = app.buttons["contact-detail.edit-card-cancel"]
        for attempt in 0..<3 where !cancel.exists {
            activate(editButton(in: app), attempt: attempt)
            _ = cancel.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(app.buttons["Luke Skywalker, card 1"].exists)
        XCTAssertTrue(app.buttons["Luke Skywalker, card 2"].exists)
        XCTAssertEqual(
            app.buttons["Luke Skywalker, card 1"].children(matching: .any).count, 0,
            "A card choice is one element (R52)."
        )
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
        XCTAssertTrue(waitUntilLiveAndHittable(cancel))
        activate(cancel, attempt: 0)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        XCTAssertTrue(detail.exists)

        // A pick opens the editor for that one card.
        let second = app.buttons["Luke Skywalker, card 2"]
        for attempt in 0..<3 where !second.exists {
            activate(editButton(in: app), attempt: attempt)
            _ = second.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(waitUntilLiveAndHittable(second))
        activate(second, attempt: 0)
        XCTAssertTrue(app.descendants(matching: .any)["screen.edit-contact"].waitForExistence(timeout: 10))
    }
}
