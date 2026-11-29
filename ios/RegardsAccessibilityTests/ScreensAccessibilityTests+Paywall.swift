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

    @MainActor
    func testSettingsRestoreWithNothingBoughtSaysSo() throws {
        let app = launchToBillingSettings("trial")
        let restore = app.buttons["settings.restore"]
        XCTAssertTrue(waitUntilLiveAndHittable(restore, timeout: 10))
        activate(restore, attempt: 0)
        let message = app.staticTexts["settings.restore.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "No purchase found for this Apple Account.")
        XCTAssertEqual(app.staticTexts["settings.lifetime-status"].label, "Free trial: 3 days left",
                       "A restore that finds nothing leaves the tier alone.")
    }

    @MainActor
    func testPaywallRestoreWithNothingBoughtSaysSo() throws {
        let app = launchToBillingSettings("trial")
        let paywall = openPaywall(in: app)
        let restore = app.buttons["paywall.restore"]
        XCTAssertTrue(waitUntilLiveAndHittable(restore, timeout: 10))
        restore.tap()
        let message = app.staticTexts["paywall.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "No purchase found for this Apple Account.")
        XCTAssertTrue(paywall.exists, "A restore that finds nothing keeps the paywall open.")
    }

    @MainActor
    func testTrialShowsNoBannerAndKeepsSetupEditorsOpen() throws {
        let app = launchToBillingSettings("trial")
        XCTAssertFalse(app.buttons["trial-ended.banner"].exists, "A running trial shows no banner.")
        let row = app.buttons["settings.reminder-windows"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertEqual(row.label, "Reminder windows", "A running trial keeps the setup editors open.")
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

/// The soft lock (TF-14 slice 3, ARCHITECTURE.md §14 PR32). `ended` puts the
/// trial 8 days in the past on the mock clock, so the tier reads free.
extension ScreensAccessibilityTests {
    @MainActor
    private func waitForBanner(in app: XCUIApplication) -> XCUIElement {
        let banner = app.buttons["trial-ended.banner"]
        XCTAssertTrue(waitUntilLiveAndHittable(banner, timeout: 10),
                      "The trial-ended banner should be hittable.")
        return banner
    }

    @MainActor
    private func assertPaywallOpens(from control: XCUIElement, in app: XCUIApplication, _ message: String) {
        let paywall = app.descendants(matching: .any)["screen.paywall"]
        for attempt in 0..<3 {
            if paywall.exists { break }
            guard waitUntilLiveAndHittable(control, timeout: 5) else { continue }
            activate(control, attempt: attempt)
            if paywall.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(paywall.exists, message)
    }

    @MainActor
    private func closePaywall(in app: XCUIApplication) {
        let notNow = app.buttons["paywall.not-now"]
        XCTAssertTrue(notNow.waitForExistence(timeout: 10))
        notNow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["screen.paywall"].waitForNonExistence(timeout: 10),
                      "Not now should close the paywall.")
    }

    @MainActor
    func testTrialEndedBannerOnEveryTabOpensPaywall() throws {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        let banner = waitForBanner(in: app)
        XCTAssertEqual(banner.label, "Your free trial has ended. Reminders keep working. Unlock to change your setup.")

        // The banner sits above the tab view, so the first row sits below the
        // banner and is not covered by it.
        let firstRow = app.descendants(matching: .any).matching(identifier: "overdue.row").firstMatch
        XCTAssertTrue(waitUntilLiveAndHittable(firstRow, timeout: 10), "The first Overdue row should stay hittable.")
        XCTAssertGreaterThanOrEqual(firstRow.frame.minY, banner.frame.maxY,
                                    "The banner must not cover the first Overdue row.")

        navigateToTab(named: "Settings", from: "screen.overdue", to: "screen.settings", in: app)
        let settingsBanner = waitForBanner(in: app)
        assertPaywallOpens(from: settingsBanner, in: app, "The banner should open the paywall.")
        XCTAssertEqual(app.staticTexts["paywall.status"].label, "Free trial ended")
        closePaywall(in: app)
        XCTAssertTrue(settingsBanner.exists, "The banner stays until the unlock.")
    }

    @MainActor
    func testTrialEndedBannerPassesAuditAtAccessibility5() throws {
        let app = launchToOverdue(
            dynamicTypeSize: "accessibility5",
            extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"]
        )
        _ = waitForBanner(in: app)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testLockedSettingsRowsOpenPaywall() throws {
        let app = launchToSettings(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        _ = waitForBanner(in: app)
        let rows = [
            ("settings.reminder-windows", "Reminder windows. Unlock to change."),
            ("settings.choose-starters", "Choose people to keep in touch with. Unlock to change."),
            ("settings.default-channel", "Default channel. Unlock to change."),
        ]
        for (id, label) in rows {
            let row = app.buttons[id]
            if !row.waitForExistence(timeout: 5) { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(id) should be a button while locked.")
            XCTAssertEqual(row.label, label)
            assertPaywallOpens(from: row, in: app, "\(id) should open the paywall while locked.")
            XCTAssertFalse(app.descendants(matching: .any)["screen.reminder-windows"].exists,
                           "\(id) must not push Reminder windows while locked.")
            XCTAssertFalse(app.descendants(matching: .any)["screen.starter-contacts"].exists,
                           "\(id) must not push Choose people while locked.")
            closePaywall(in: app)
        }
        // The locked Default channel row is a plain button: no menu opened.
        XCTAssertFalse(app.buttons["Call"].exists, "The locked Default channel row must not open its menu.")
        XCTAssertTrue(app.descendants(matching: .any)["screen.settings"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// The lock holds back setup only: Caught up keeps working and persists.
    @MainActor
    func testTrialEndedCaughtUpStillPersists() {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        _ = waitForBanner(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "overdue.row").firstMatch
        XCTAssertTrue(waitUntilLiveAndHittable(row, timeout: 10))
        let name = String(row.label.split(separator: ",").first ?? Substring(row.label))

        revealLeadingSwipeAction(on: row)
        let caughtUp = app.buttons.element(matching: NSPredicate(format: "label == %@", "Mark \(name) caught up"))
        XCTAssertTrue(waitUntilLiveAndHittable(caughtUp, timeout: 5),
                      "Swiping right should reveal Caught up while locked.")
        activate(caughtUp, attempt: 0)
        let gone = NSPredicate { _, _ in
            !app.descendants(matching: .any).matching(identifier: "overdue.row").allElementsBoundByIndex
                .contains(where: { $0.label.hasPrefix(name) })
        }
        expectation(for: gone, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.descendants(matching: .any)["screen.paywall"].exists,
                       "Caught up must not open the paywall.")
    }

    @MainActor
    func testEndedSettingsShowsTrialEndedAndUnlockOpensPaywall() throws {
        let app = launchToBillingSettings("ended")
        XCTAssertEqual(app.staticTexts["settings.lifetime-status"].label, "Free trial ended")
        XCTAssertEqual(app.buttons["settings.unlock"].label, "Unlock lifetime access")
        XCTAssertTrue(app.buttons["settings.restore"].exists)
        _ = openPaywall(in: app)
        XCTAssertEqual(app.staticTexts["paywall.status"].label, "Free trial ended")
    }

    /// Buying from the banner's paywall clears the lock: the banner goes and
    /// the 3 setup rows are editors again.
    @MainActor
    func testPurchaseWhileLockedRemovesBannerAndReopensEditors() throws {
        let app = launchToSettings(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        let banner = waitForBanner(in: app)
        XCTAssertTrue(app.buttons["settings.reminder-windows"].waitForExistence(timeout: 10))
        assertPaywallOpens(from: banner, in: app, "The banner should open the paywall.")
        let unlock = app.buttons["paywall.unlock"]
        let priced = NSPredicate(format: "label == %@", "Unlock for $4.99")
        expectation(for: priced, evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        unlock.tap()

        XCTAssertTrue(app.descendants(matching: .any)["screen.paywall"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "Lifetime access removes the banner.")
        let rows = ["settings.reminder-windows", "settings.choose-starters", "settings.default-channel"]
        let editors = NSPredicate { _, _ in
            rows.allSatisfy {
                let row = app.descendants(matching: .any)[$0]
                return row.exists && !row.label.hasSuffix("Unlock to change.")
            }
        }
        expectation(for: editors, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
    }

    /// A pending purchase (Ask to Buy) keeps the lock and the banner.
    @MainActor
    func testPendingPurchaseWhileLockedKeepsBanner() throws {
        let app = launchToSettings(extraLaunchEnvironment: [
            "REGARDS_UI_TEST_ENTITLEMENT": "ended",
            "REGARDS_UI_TEST_PURCHASE_OUTCOME": "pending",
        ])
        let banner = waitForBanner(in: app)
        assertPaywallOpens(from: banner, in: app, "The banner should open the paywall.")
        let unlock = app.buttons["paywall.unlock"]
        let priced = NSPredicate(format: "label == %@", "Unlock for $4.99")
        expectation(for: priced, evaluatedWith: unlock)
        waitForExpectations(timeout: 10)
        unlock.tap()
        XCTAssertTrue(app.staticTexts["paywall.message"].waitForExistence(timeout: 10))
        closePaywall(in: app)
        XCTAssertTrue(banner.exists, "A pending purchase doesn't unlock.")
    }

    /// Snooze, like Caught up, keeps working and persists while locked.
    @MainActor
    func testTrialEndedSnoozeStillPersists() {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        _ = waitForBanner(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "overdue.row").firstMatch
        XCTAssertTrue(waitUntilLiveAndHittable(row, timeout: 10))
        let name = String(row.label.split(separator: ",").first ?? Substring(row.label))

        revealTrailingSwipeAction(on: row)
        let snooze = app.buttons.element(matching: NSPredicate(format: "label == %@", "Snooze \(name) 1 week"))
        XCTAssertTrue(waitUntilLiveAndHittable(snooze, timeout: 5),
                      "Swiping left should reveal Snooze while locked.")
        activate(snooze, attempt: 0)
        let gone = NSPredicate { _, _ in
            !app.descendants(matching: .any).matching(identifier: "overdue.row").allElementsBoundByIndex
                .contains(where: { $0.label.hasPrefix(name) })
        }
        expectation(for: gone, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.descendants(matching: .any)["screen.paywall"].exists,
                       "Snooze must not open the paywall.")
    }

    /// TF-09's Edit Contact Save and the channel Change sheet keep working
    /// while locked. Saves go to the DEBUG in-memory writer.
    @MainActor
    func testTrialEndedEditContactSaveAndChannelChangeStillWork() throws {
        let app = openEditContact(environment: ["REGARDS_UI_TEST_ENTITLEMENT": "ended"])
        let paywall = app.descendants(matching: .any)["screen.paywall"]
        let banner = waitForBanner(in: app)
        XCTAssertGreaterThanOrEqual(app.navigationBars.firstMatch.frame.minY, banner.frame.maxY,
                                    "The banner must not cover a pushed screen's navigation bar.")
        assertEditForm(in: app, firstName: "Leia")
        replaceText(in: app.textFields["edit-contact.field-last"], with: "Solo")

        let save = app.navigationBars.buttons["edit-contact.save"]
        XCTAssertTrue(waitUntilLiveAndHittable(save, timeout: 10), "Save should stay hittable while locked.")
        navigate(from: "screen.edit-contact", to: "screen.contact-detail", triggerDescription: "Save", in: app) {
            save
        }
        XCTAssertTrue(app.staticTexts["Leia Solo"].waitForExistence(timeout: 10),
                      "Contact Detail should show the saved name while locked.")
        XCTAssertFalse(paywall.exists, "Save must not open the paywall.")

        openChannelChoice(in: app)
        XCTAssertFalse(paywall.exists, "Change must open the channel sheet, not the paywall.")
        let inPerson = app.buttons["contact-detail.channel-choice.in_person"]
        XCTAssertTrue(waitUntilLiveAndHittable(inPerson))
        activate(inPerson, attempt: 0)
        let summary = app.descendants(matching: .any)["contact-detail.channel-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        let readsInPerson = NSPredicate(format: "label BEGINSWITH 'In person'")
        wait(for: [expectation(for: readsInPerson, evaluatedWith: summary)], timeout: 10)
        XCTAssertFalse(paywall.exists, "A channel pick must not open the paywall.")
    }

    @MainActor
    func testLifetimeShowsNoBanner() throws {
        let app = launchToBillingSettings("lifetime")
        let unlocked = NSPredicate(format: "label == %@", "Lifetime access unlocked")
        expectation(for: unlocked, evaluatedWith: app.staticTexts["settings.lifetime-status"])
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons["trial-ended.banner"].exists, "Lifetime access shows no banner.")
        XCTAssertTrue(app.descendants(matching: .any)["settings.reminder-windows"].isHittable)
        XCTAssertEqual(app.buttons["settings.reminder-windows"].label, "Reminder windows",
                       "Lifetime access keeps the editors open.")
    }
}
