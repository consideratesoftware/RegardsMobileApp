import XCTest

// Merge Duplicates (TF-10, §10 item 6) on the duplicate fixture: the 2 Luke
// cards are one high-match suggestion. Merge moves them to the Merged
// section, Unmerge brings the suggestion back, and Skip hides it.
extension ScreensAccessibilityTests {
    @MainActor
    private func launchToMergeSuggestion() -> XCUIApplication {
        let app = launchToSettings(includeDuplicateFixture: true)
        navigateFromSettings(
            triggerIdentifier: "settings.find-duplicate-contacts",
            to: "screen.merge-duplicates",
            in: app
        )
        XCTAssertTrue(app.buttons["merge-duplicates.merge"].waitForExistence(timeout: 10))
        return app
    }

    /// Taps `element` until `expected` shows, with the suite's bounded retry.
    @MainActor
    private func tap(_ element: XCUIElement, until expected: XCUIElement) {
        for attempt in 0..<3 where !expected.exists {
            if waitUntilLiveAndHittable(element) { activate(element, attempt: attempt) }
            _ = expected.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(expected.exists)
    }

    @MainActor
    func testMergeDuplicatesSuggestionPassesAudit() throws {
        let app = launchToMergeSuggestion()
        XCTAssertEqual(app.buttons["merge-duplicates.merge"].label, "Merge Luke Skywalker and Luke Skywalker")
        XCTAssertEqual(app.buttons["merge-duplicates.skip"].label, "Skip Luke Skywalker and Luke Skywalker")
        XCTAssertTrue(app.buttons["merge-duplicates.link"].exists)
        XCTAssertFalse(app.buttons["merge-duplicates.unmerge"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
        XCTAssertEqual(
            app.buttons["merge-duplicates.primary-a"].children(matching: .any).count, 0,
            "A card tile is one element (R52)."
        )
    }

    @MainActor
    func testMergeThenUnmergeRoundTrip() throws {
        let app = launchToMergeSuggestion()
        let unmerge = app.buttons["merge-duplicates.unmerge"]
        tap(app.buttons["merge-duplicates.merge"], until: unmerge)
        XCTAssertEqual(unmerge.label, "Unmerge Luke Skywalker and Luke Skywalker")
        XCTAssertEqual(unmerge.children(matching: .any).count, 0, "Unmerge is one element (R52).")
        XCTAssertFalse(app.buttons["merge-duplicates.merge"].exists, "The merged pair is no longer a suggestion.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        let merge = app.buttons["merge-duplicates.merge"]
        tap(unmerge, until: merge)
        XCTAssertFalse(unmerge.exists)
    }

    @MainActor
    func testSkipRemovesTheSuggestion() {
        let app = launchToMergeSuggestion()
        let skip = app.buttons["merge-duplicates.skip"]
        XCTAssertTrue(waitUntilLiveAndHittable(skip))
        for attempt in 0..<3 where skip.exists {
            activate(skip, attempt: attempt)
            _ = skip.waitForNonExistence(timeout: 10)
        }
        XCTAssertFalse(skip.exists)
        XCTAssertFalse(app.buttons["merge-duplicates.merge"].exists)
        XCTAssertTrue(app.staticTexts["No duplicates found."].exists)
    }

    @MainActor
    func testLinkContactsSheetPassesAudit() throws {
        let app = launchToMergeSuggestion()
        let sheet = app.descendants(matching: .any)["screen.link-contacts"]
        let link = app.buttons["link-contacts.link"]
        tap(app.buttons["merge-duplicates.link"], until: link)
        XCTAssertTrue(sheet.exists)
        XCTAssertFalse(link.isEnabled, "Link waits for 2 picks.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        let rows = app.buttons.matching(identifier: "link-contacts.row")
        let first = rows.element(boundBy: 0)
        let second = rows.element(boundBy: 1)
        XCTAssertTrue(waitUntilLiveAndHittable(first))
        XCTAssertEqual(first.children(matching: .any).count, 0, "A link row is one element (R52).")
        activate(first, attempt: 0)
        XCTAssertTrue(waitUntilLiveAndHittable(second))
        activate(second, attempt: 0)
        XCTAssertTrue(link.isEnabled)
        XCTAssertTrue(first.isSelected)
        activate(link, attempt: 0)
        XCTAssertTrue(link.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["picked by you"].waitForExistence(timeout: 10))
    }
}
