import XCTest

/// The Settings Lifetime access and Support cards and the paywall sheet
/// (TF-14). `REGARDS_UI_TEST_ENTITLEMENT` gives the mock launch the DEBUG
/// billing fake, whose clock is the mock runtime's frozen clock: `trial`
/// started 4 days ago, `ended` 8 days ago, `lifetime` owns the unlock. The
/// UI test target can't import the app module, so identifiers and copy repeat
/// the ones the app sets.
extension ScreensAccessibilityTests {
    @MainActor
    private func launchToBillingSettings(
        _ entitlement: String,
        dynamicTypeSize: String? = nil,
        extra: [String: String] = [:]
    ) -> XCUIApplication {
        var environment = extra
        environment["REGARDS_UI_TEST_ENTITLEMENT"] = entitlement
        let app = launchToSettings(dynamicTypeSize: dynamicTypeSize, extraLaunchEnvironment: environment)
        XCTAssertTrue(
            app.staticTexts["settings.lifetime-status"].waitForExistence(timeout: 10),
            "Settings should show the Lifetime access status."
        )
        return app
    }

    @MainActor
    private func openPaywall(in app: XCUIApplication) -> XCUIElement {
        let paywall = app.descendants(matching: .any)["screen.paywall"]
        let unlock = app.buttons["settings.unlock"]
        for attempt in 0..<3 {
            if paywall.exists { break }
            guard waitUntilLiveAndHittable(unlock, timeout: 5) else { continue }
            activate(unlock, attempt: attempt)
            if paywall.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(paywall.exists, "Unlock lifetime access should open the paywall.")
        return paywall
    }

    @MainActor
    func testSettingsTrialShowsDaysLeftAndUnlock() throws {
        let app = launchToBillingSettings("trial")
        XCTAssertEqual(app.staticTexts["settings.lifetime-status"].label, "Free trial: 3 days left")
        XCTAssertEqual(app.buttons["settings.unlock"].label, "Unlock lifetime access")
        XCTAssertEqual(app.buttons["settings.restore"].label, "Restore purchases")
        XCTAssertFalse(app.staticTexts["settings.support.note"].exists,
                       "Tips show only after lifetime access.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testPaywallPassesAudit() throws {
        let app = launchToBillingSettings("trial")
        _ = openPaywall(in: app)
        let unlock = app.buttons["paywall.unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        let priced = NSPredicate(format: "label == %@", "Unlock for $4.99")
        expectation(for: priced, evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(app.staticTexts["paywall.status"].label, "Free trial: 3 days left")
        XCTAssertTrue(app.buttons["paywall.restore"].exists)
        XCTAssertTrue(app.buttons["paywall.not-now"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        app.buttons["paywall.not-now"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.paywall"].waitForNonExistence(timeout: 10),
                      "Not now should close the paywall.")
    }

    @MainActor
    func testPaywallPassesAuditAtAccessibility5() throws {
        let app = launchToBillingSettings("trial", dynamicTypeSize: "accessibility5")
        _ = openPaywall(in: app)
        XCTAssertTrue(app.buttons["paywall.unlock"].waitForExistence(timeout: 10))
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testPaywallPurchaseUnlocksAndDismisses() throws {
        let app = launchToBillingSettings("trial")
        let paywall = openPaywall(in: app)
        let unlock = app.buttons["paywall.unlock"]
        let priced = NSPredicate(format: "label == %@", "Unlock for $4.99")
        expectation(for: priced, evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        unlock.tap()

        XCTAssertTrue(paywall.waitForNonExistence(timeout: 10), "A purchase should close the paywall.")
        let status = app.staticTexts["settings.lifetime-status"]
        let unlocked = NSPredicate(format: "label == %@", "Lifetime access unlocked")
        expectation(for: unlocked, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons["settings.unlock"].exists)
        XCTAssertTrue(app.staticTexts["settings.support.note"].waitForExistence(timeout: 10),
                      "Lifetime access should show the Support card.")
    }

    @MainActor
    func testPaywallPendingPurchaseShowsWaitingMessage() throws {
        let app = launchToBillingSettings("trial", extra: ["REGARDS_UI_TEST_PURCHASE_OUTCOME": "pending"])
        let paywall = openPaywall(in: app)
        let unlock = app.buttons["paywall.unlock"]
        let priced = NSPredicate(format: "label == %@", "Unlock for $4.99")
        expectation(for: priced, evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        unlock.tap()

        let message = app.staticTexts["paywall.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "Your purchase is waiting for approval. It unlocks when it's approved.")
        XCTAssertTrue(paywall.exists, "A pending purchase keeps the paywall open.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testPaywallPriceLoadFailureOffersRetry() throws {
        let app = launchToBillingSettings("trial", extra: ["REGARDS_UI_TEST_PRODUCTS": "fail"])
        _ = openPaywall(in: app)
        let failure = app.staticTexts["paywall.load-failed"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertEqual(failure.label, "Couldn't load the price from the App Store.")
        let retry = app.buttons["paywall.retry"]
        XCTAssertTrue(retry.exists)
        XCTAssertEqual(retry.label, "Try Again")
        XCTAssertFalse(app.buttons["paywall.unlock"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// Restore stays in lifetime (ARCHITECTURE.md §4, §20 playbook d): it
    /// still runs and brings back bought tips.
    @MainActor
    func testLifetimeSettingsShowsTipsAndNoRestore() throws {
        let app = launchToBillingSettings("lifetime")
        XCTAssertEqual(app.staticTexts["settings.lifetime-status"].label, "Lifetime access unlocked")
        XCTAssertFalse(app.buttons["settings.unlock"].exists)
        let restore = app.buttons["settings.restore"]
        XCTAssertTrue(restore.exists, "Restore stays in Settings once lifetime.")

        let coffee = app.buttons["settings.tip.tip.coffee"]
        if !coffee.waitForExistence(timeout: 10) { app.swipeUp() }
        XCTAssertTrue(coffee.waitForExistence(timeout: 10))
        XCTAssertEqual(coffee.label, "Coffee, $2.99")
        XCTAssertEqual(app.buttons["settings.tip.tip.thanks"].label, "Thanks, $6.99")
        XCTAssertEqual(app.buttons["settings.tip.tip.feature"].label, "Fund the next feature, $14.99")

        activate(restore, attempt: 0)
        let message = app.staticTexts["settings.restore.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "Purchase restored.")
    }

    @MainActor
    func testTipJarPassesAudit() throws {
        let app = launchToBillingSettings("lifetime")
        let coffee = app.buttons["settings.tip.tip.coffee"]
        if !coffee.waitForExistence(timeout: 10) { app.swipeUp() }
        XCTAssertTrue(waitUntilLiveAndHittable(coffee, timeout: 10))
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        coffee.tap()
        let thanks = app.staticTexts["settings.tip.tip.coffee"]
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "A bought tip should turn into text.")
        XCTAssertEqual(thanks.label, "Coffee. Thank you.")
        XCTAssertFalse(app.buttons["settings.tip.tip.coffee"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// A mock launch without the entitlement variable has no billing, so every
    /// other UI test runs on the Settings screen it was written against.
    @MainActor
    func testNoBillingLaunchShowsNoPurchaseCard() throws {
        let app = launchToSettings()
        XCTAssertTrue(app.descendants(matching: .any)["settings.reminder-windows"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["settings.lifetime-status"].exists)
        XCTAssertFalse(app.buttons["settings.unlock"].exists)
        XCTAssertFalse(app.buttons["settings.restore"].exists)
    }
}
