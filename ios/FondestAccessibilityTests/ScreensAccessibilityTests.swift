import XCTest

/// Audits each major screen through real tab and push interactions.
/// The merge policy and sensory carve-outs live in
/// `ios/docs/accessibility.md`.
final class ScreensAccessibilityTests: XCTestCase {

    /// Structural checks are the enabled automated audit set. `contrast` and
    /// `dynamicType` stay excluded, each with its own written carve-out in
    /// `ios/docs/accessibility.md`. `hitRegion` joins this round (staged
    /// review round 11): it was excluded "by association" with the other
    /// sensory categories, with no individual justification of its own.
    /// Running it across every screen found two real, now-fixed undersized
    /// targets (the old read-only Edit Contact rows, which TF-09's form
    /// replaced, and `LogOtherChannelSheet`'s Cancel button — both
    /// `.frame(minHeight: 44)` with no `.contentShape`, which measured no
    /// different via `XCUIElement.frame` than an unconstrained view; see
    /// `LogOtherChannelSheet`'s doc comment for the fix and how it was
    /// confirmed) and nothing else —
    /// worth keeping on, unlike `textClipped` below.
    ///
    /// `textClipped` was trialed the same way and reverted — not because it
    /// found nothing, but because of what running it broadly actually
    /// showed. It caught one real, now-fixed bug
    /// (`OnboardingScreen.allowButton`'s hardcoded `frame(height: 54)`
    /// clipping "Allow contacts access" at `accessibility5`). It also
    /// flagged roughly half of every other screen this round, including
    /// Overdue and Contact Detail at the plain default content size — both
    /// confirmed via an actual XCTest screenshot to render every string on
    /// screen fully, with nothing visibly clipped. The issue text on every
    /// one of those ("Text of this SwiftUI.AccessibilityNode may be clipped
    /// at *larger* Dynamic Type sizes") is the tell: on this Xcode/iOS
    /// toolchain, `textClipped` is a predictive heuristic over the view
    /// hierarchy, not an as-rendered defect detector, and it fires on
    /// ordinary multi-element layouts with no visible problem far more
    /// often than it finds a real one. A blanket gate with that signal-to-
    /// noise ratio trains reviewers to wave failures through rather than
    /// read them, which is worse for accessibility outcomes than leaving it
    /// off the automated sweep. See `ios/docs/accessibility.md`'s carve-out
    /// section for the full writeup and the recommended way to use it
    /// instead: as a targeted, temporary diagnostic when investigating a
    /// specific reported layout complaint — exactly how it was used to
    /// confirm the row-crowding bug this same round started from.
    static let structuralAuditCategories: XCUIAccessibilityAuditType = [
        .elementDetection,
        .sufficientElementDescription,
        .trait,
        .hitRegion
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Tab-root screens

    @MainActor
    func testContactsTabPassesAudit() throws {
        let app = launchToOverdue()
        navigateToTab(
            named: "Contacts",
            from: "screen.overdue",
            to: "screen.contacts",
            in: app
        )
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testSettingsTabPassesAudit() throws {
        let app = launchToSettings()
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    // MARK: - Pushed screens

    @MainActor
    func testReminderWindowsPassesAudit() throws {
        let app = launchToSettings()
        navigateFromSettings(
            triggerIdentifier: "settings.reminder-windows",
            to: "screen.reminder-windows",
            in: app
        )
        // Day pills are Buttons: the label is the day name, the value says
        // whether it is allowed. The second T pill must announce Thursday.
        let thursday = app.buttons["Thursday"]
        XCTAssertTrue(thursday.waitForExistence(timeout: 5),
                      "The second T day pill must announce Thursday, not Tuesday.")
        XCTAssertEqual(thursday.value as? String, "allowed")
        XCTAssertEqual(app.buttons["Sunday"].value as? String, "not allowed")
        XCTAssertEqual(app.buttons["Saturday"].value as? String, "not allowed")
        // Rounded: layout reports 43.99999999999997 for a 44pt frame.
        XCTAssertGreaterThanOrEqual(thursday.frame.height.rounded(), 44, "Day pills need a 44pt touch target.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testMergeDuplicatesPassesAudit() throws {
        let app = launchToSettings()
        navigateFromSettings(
            triggerIdentifier: "settings.find-duplicate-contacts",
            to: "screen.merge-duplicates",
            in: app
        )
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testTransparencyPassesAudit() throws {
        let app = launchToSettings()
        navigateFromSettings(
            triggerIdentifier: "settings.transparency",
            to: "screen.transparency",
            in: app
        )
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testOnboardingPassesAudit() throws {
        // The Contacts pre-prompt. Settings no longer links to it (TF-11
        // slice 2 removed the inert "Onboarding preview" row), and a fresh
        // install now starts at the concept screen (slice 3), so the only way
        // here is Get started.
        let app = XCUIApplication()
        app.launchArguments.append("--fondest-first-launch-runtime")
        app.launch()
        app.passOnboardingConcept()
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testContactDetailPassesAudit() throws {
        let app = launchToContactDetailFromContacts()
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testEditContactPassesAudit() throws {
        let app = launchToContactDetailFromContacts()
        navigate(
            from: "screen.contact-detail",
            to: "screen.edit-contact",
            triggerDescription: "Edit",
            in: app
        ) {
            editButton(in: app)
        }
        assertEditForm(in: app)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// Extended, round 12: this used to stop at Contact Detail
    /// (`assertEditRoundTrip`'s one pop). It now continues one more pop back
    /// to Contacts, absorbing what `testEditContactBackReturnsTo
    /// OverdueContactDetail` / `...UpcomingContactDetail` used to uniquely
    /// prove — a full two-level `NavigationStack` unwind (Edit Contact →
    /// Contact Detail → tab root) — before those two were deleted. Overdue
    /// and Upcoming can no longer push Contact Detail at all (round 12, see
    /// `ARCHITECTURE.md` R52), so the specific stacks those tests exercised
    /// no longer exist; the *mechanism* they proved (a per-tab
    /// `NavigationStack` pops correctly through more than one level) is
    /// per-tab-generic, not specific to which tab owns the stack, so one
    /// representative route — Contacts, the sole route left to Contact
    /// Detail from these two screens — covers it. Not duplicating
    /// `testEditContactPassesAudit`'s own audit call here; that coverage
    /// already exists on the Contacts route.
    @MainActor
    func testEditContactBackReturnsToContactDetailThenContacts() {
        let app = launchToContactDetailFromContacts()
        assertEditRoundTrip(in: app)
        navigate(
            from: "screen.contact-detail",
            to: "screen.contacts",
            triggerDescription: "Contacts back button",
            in: app
        ) {
            app.navigationBars.buttons.element(boundBy: 0)
        }
    }

    /// The Contacts stack must preserve Edit Contact across a tab switch,
    /// then support a second Edit push after returning through Back.
    @MainActor
    func testEditContactSurvivesContactsTabRoundTripAndRepeats() {
        let app = launchToContactDetailFromContacts()
        navigate(
            from: "screen.contact-detail",
            to: "screen.edit-contact",
            triggerDescription: "Edit",
            in: app
        ) {
            editButton(in: app)
        }
        assertEditForm(in: app)

        navigateToTab(
            named: "Overdue",
            from: "screen.edit-contact",
            to: "screen.overdue",
            in: app
        )
        navigateToTab(
            named: "Contacts",
            from: "screen.overdue",
            to: "screen.edit-contact",
            in: app
        )
        assertEditForm(in: app)

        // The form's model lives on Contact Detail, built once at Edit. Text
        // typed here survives a tab round trip and a background and
        // foreground, both of which redraw Contact Detail.
        let lastName = app.textFields["edit-contact.field-last"]
        XCTAssertTrue(waitUntilLiveAndHittable(lastName))
        lastName.tap()
        // Return ends editing, so the keyboard no longer covers the tab bar.
        lastName.typeText("zz\n")
        let typed = lastName.value as? String ?? ""
        XCTAssertTrue(typed.hasSuffix("zz"), "The last-name field should hold the typed text. Value: '\(typed)'")
        navigateToTab(named: "Overdue", from: "screen.edit-contact", to: "screen.overdue", in: app)
        navigateToTab(named: "Contacts", from: "screen.overdue", to: "screen.edit-contact", in: app)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(lastName.waitForExistence(timeout: 10))
        XCTAssertEqual(lastName.value as? String, typed, "Typed text should survive Contact Detail redraws.")

        discardEdits(in: app)
        assertEditRoundTrip(in: app)
    }

    /// Regression guard for the per-push VM factory: tapping two different
    /// contacts in succession must show the second contact's data, not the
    /// first's. Guards against a future refactor that accidentally reuses
    /// the view's identity across pushes.
    ///
    /// Moved from Overdue to Contacts, round 12: Overdue's row no longer
    /// pushes Contact Detail at all (`ARCHITECTURE.md` R52), so the
    /// `contactDetail(for:)` factory this test protects is unreachable
    /// through it. Contacts is the one screen still reaching Contact Detail
    /// via a stable-ID push per row (`AllContactsScreen`'s
    /// `NavigationLink(value: contact.id)`), so the regression moved with
    /// it rather than being dropped.
    @MainActor
    func testContactsNavigationShowsDistinctContacts() {
        let app = launchToOverdue()
        navigateToTab(named: "Contacts", from: "screen.overdue", to: "screen.contacts", in: app)
        let contacts = app.descendants(matching: .any)["screen.contacts"]
        let detail = app.descendants(matching: .any)["screen.contact-detail"]
        // All Contacts rows resolve as buttons with no shared stable
        // identifier — see `launchToContactDetailFromContacts`'s matching
        // comment.
        let contactsButtons = contacts.descendants(matching: .button)

        func openRow(at index: Int) -> String {
            for attempt in 0..<3 {
                if detail.exists, !contacts.exists { break }
                let row = contactsButtons.element(boundBy: index)
                guard waitUntilLiveAndHittable(row, timeout: 10) else { continue }
                activate(row, attempt: attempt)
                if detail.waitForExistence(timeout: 10), contacts.waitForNonExistence(timeout: 10) { break }
            }
            XCTAssertTrue(editButton(in: app).waitForExistence(timeout: 10))
            // The hero header text is the only `staticText` child with an
            // `.isHeader` trait on this screen.
            return app.descendants(matching: .any)["screen.contact-detail"]
                .staticTexts
                .matching(NSPredicate(format: "traits & %llu != 0", UIAccessibilityTraits.header.rawValue))
                .firstMatch.label
        }

        let firstName = openRow(at: 0)
        navigate(
            from: "screen.contact-detail",
            to: "screen.contacts",
            triggerDescription: "Contacts back button",
            in: app
        ) {
            app.navigationBars.buttons.element(boundBy: 0)
        }

        XCTAssertTrue(contacts.waitForExistence(timeout: 10))
        let secondName = openRow(at: 1)

        XCTAssertNotEqual(
            firstName,
            secondName,
            "Contact Detail must rebuild its VM per push so two consecutive taps show different contacts."
        )
    }
}
