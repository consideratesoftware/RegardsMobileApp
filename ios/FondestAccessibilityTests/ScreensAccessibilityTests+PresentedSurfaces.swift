import XCTest

/// Coverage for the presented UI Contact Detail and the two list screens
/// own outright — Contact Detail's Log other channel picker, and Overdue /
/// Upcoming's channel-preview alert (round 12) — plus the Detail-side-snooze
/// regression that depends on reaching Contact Detail at all. Split from
/// `ScreensAccessibilityTests+RowActions.swift` purely to stay under the
/// linter's file-length limit; that file's own doc comment has the full
/// round-12 context these tests share.
extension ScreensAccessibilityTests {

    /// Accessibility FIX item, not optional (staged review): Log other's
    /// picker is presented UI with its own accessibility tree — it needs the
    /// same audit coverage every other screen gets, not just a "the trigger
    /// button exists" check.
    ///
    /// This used to open a `confirmationDialog`, which on the OS this
    /// shipped against rendered as an anchored, translucent popover with no
    /// reachable Cancel control at all — `.presentationCompactAdaptation
    /// (.sheet)`, added to force the standard action-sheet presentation,
    /// didn't change that (confirmed live via an accessibility-tree dump:
    /// still a `Popover` container, no "Cancel" button anywhere, dismissal
    /// only through a `PopoverDismissRegion` VoiceOver can't discover —
    /// device report: "I can't get the voiceover to dismiss the picker").
    /// `LogOtherChannelSheet` replaces it with a `.sheet` this app controls
    /// outright, with a real, labeled Cancel button — this test is the
    /// assertion that would have caught the original defect, and its
    /// absence is why the `.presentationCompactAdaptation` fix shipped
    /// without actually fixing anything.
    ///
    /// "Picker is open" is detected on `cancel` itself, a leaf, not a
    /// container: an earlier version queried the `List`'s own identifier for
    /// this, and a live accessibility-tree dump showed that identifier
    /// resolving fine while `cancel` — placed as a trailing row *inside*
    /// that same `List` at the time — didn't exist in the tree at all
    /// (`List` is a lazy, virtualized `UICollectionView`; a row placed after
    /// all 13 channel rows is never scrolled into view by anything in this
    /// flow, so it's never instantiated). `LogOtherChannelSheet` now puts
    /// Cancel outside the `List` for exactly this reason — see its doc
    /// comment — which also makes it the right leaf to gate on here: no
    /// container identifier anywhere in that view for this test to depend
    /// on, and one query serves both "is it open" and the dismissal
    /// assertion below.
    ///
    /// Reroutes to Contact Detail via Contacts (round 12): this used to
    /// reach Contact Detail from an Overdue row tap; that tap now opens the
    /// channel-preview alert instead (see
    /// `testOverdueChannelPreviewPassesAuditAndDismisses` below), so this
    /// test — whose actual subject is the Log other picker, not how you get
    /// to Contact Detail — takes the one route that still reaches it.
    @MainActor
    func testLogOtherChannelPickerPassesAudit() throws {
        let app = launchToOverdue()
        openContactDetail(named: "Leia Organa", fromTabIdentifier: "screen.overdue", in: app)
        let logOther = app.descendants(matching: .any)["contact-detail.log-other"]
        XCTAssertTrue(logOther.waitForExistence(timeout: 10))

        // A single bare tap on `logOther` can still be dropped by the
        // simulator the same way row/tab taps can (the documented PR
        // #11/#12 flake this file's other navigation helpers all guard
        // against with bounded retries) — this one needs its own retry loop
        // since `navigate(...)` assumes the source screen disappears, which
        // a modal sheet over Contact Detail never does.
        let cancel = app.descendants(matching: .any)["contact-detail.log-other-cancel"]
        for attempt in 0..<3 {
            guard waitUntilLiveAndHittable(logOther) else { continue }
            activate(logOther, attempt: attempt)
            if cancel.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(cancel.exists, "Log other should open the channel picker.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        // The blocker this closes: a real, labeled, hittable Cancel control
        // that actually dismisses the picker — not a tap-outside region
        // VoiceOver never surfaces.
        XCTAssertTrue(waitUntilLiveAndHittable(cancel))
        activate(cancel, attempt: 0)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
    }

    /// A row tap opens the contact's channel (TF-08). With the `opens` stub
    /// the URL "opens", the interaction is recorded, and the row leaves
    /// Overdue with no alert. The stub keeps the test from leaving the app.
    @MainActor
    func testOverdueRowTapOpensChannelAndClearsRow() throws {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_DEEP_LINKS": "opens"])
        let plainRow = app.descendants(matching: .any)["overdue.row"]
        XCTAssertTrue(plainRow.waitForExistence(timeout: 10))
        let rows = app.descendants(matching: .any).matching(identifier: "overdue.row")
        let before = rows.count
        let row = rows.firstMatch
        XCTAssertTrue(waitUntilLiveAndHittable(row))
        activate(row, attempt: 0)

        let deadline = Date().addingTimeInterval(10)
        while rows.count >= before, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertLessThan(rows.count, before, "A successful open should clear the row from Overdue.")
        XCTAssertFalse(app.alerts.firstMatch.exists, "A successful open shows no alert.")
        XCTAssertFalse(app.descendants(matching: .any)["screen.contact-detail"].exists)
    }

    /// The failure alert (`ChannelAction`) is presented UI with its own
    /// accessibility tree, same as Log other above: it passes the structural
    /// audit while open, and has a real, reachable OK button. A failed open
    /// writes nothing, so the row stays.
    ///
    /// `.elementDetection` excluded here only, not from
    /// `Self.structuralAuditCategories` generally: with a native `.alert`
    /// open, it deterministically reports 3 "Potentially inaccessible text"
    /// issues and none with the alert closed anywhere else in this suite.
    /// `XCUIAccessibilityAuditIssue.element` is `nil` for this message, so
    /// there is no element-level proof either way. A real-device VoiceOver
    /// pass on this alert (`ios/docs/accessibility-smoke.md`) is the
    /// tie-breaker this suite cannot provide.
    @MainActor
    func testOverdueChannelFailurePassesAuditAndDismisses() throws {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_DEEP_LINKS": "fails"])
        let plainRow = app.descendants(matching: .any)["overdue.row"]
        XCTAssertTrue(plainRow.waitForExistence(timeout: 10))
        let row = app.descendants(matching: .any)
            .matching(identifier: "overdue.row")
            .firstMatch

        let okButton = app.buttons["OK"]
        for attempt in 0..<3 {
            guard waitUntilLiveAndHittable(row) else { continue }
            activate(row, attempt: attempt)
            if okButton.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(okButton.exists, "A failed open from an Overdue row should show the channel alert.")
        XCTAssertTrue(
            app.alerts.firstMatch.label.hasPrefix("Couldn't "),
            "The alert title should say which action failed."
        )
        XCTAssertFalse(app.descendants(matching: .any)["screen.contact-detail"].exists)
        XCTAssertTrue(waitUntilLiveAndHittable(okButton))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])

        activate(okButton, attempt: 0)
        XCTAssertTrue(okButton.waitForNonExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["screen.overdue"].exists,
            "Dismissing the alert should return to Overdue."
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["overdue.row"].exists,
            "A failed open must not clear the row."
        )
    }

    /// See `testOverdueChannelFailurePassesAuditAndDismisses` for the full
    /// reasoning: identical shape, Upcoming's row instead of Overdue's.
    @MainActor
    func testUpcomingChannelFailurePassesAuditAndDismisses() throws {
        let app = launchToOverdue(extraLaunchEnvironment: ["REGARDS_UI_TEST_DEEP_LINKS": "fails"])
        navigateToTab(named: "Upcoming", from: "screen.overdue", to: "screen.upcoming", in: app)
        let plainRow = app.descendants(matching: .any)["upcoming.row"]
        XCTAssertTrue(plainRow.waitForExistence(timeout: 10))
        let row = app.descendants(matching: .any)
            .matching(identifier: "upcoming.row")
            .firstMatch

        let okButton = app.buttons["OK"]
        for attempt in 0..<3 {
            guard waitUntilLiveAndHittable(row) else { continue }
            activate(row, attempt: attempt)
            if okButton.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(okButton.exists, "A failed open from an Upcoming row should show the channel alert.")
        XCTAssertFalse(app.descendants(matching: .any)["screen.contact-detail"].exists)
        XCTAssertTrue(waitUntilLiveAndHittable(okButton))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])

        activate(okButton, attempt: 0)
        XCTAssertTrue(okButton.waitForNonExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["screen.upcoming"].exists,
            "Dismissing the alert should return to Upcoming."
        )
    }

    /// Pins what the app actually does after a Contact Detail Snooze, not
    /// just what `load()` does when called directly (unit-tested already):
    /// `ReminderRepository` writes have no `observeTracked()`-style push, so
    /// Overdue only notices a Detail-side Snooze through `.onAppear` firing
    /// again.
    ///
    /// Reroutes through Contacts and returns by *switching tabs*, not by
    /// popping a `NavigationStack` (round 12): Overdue can no longer reach
    /// Contact Detail through its own row, so the only surviving path this
    /// test can exercise is Contacts → Contact Detail → Snooze → switch back
    /// to the Overdue tab. That is a materially different trigger than the
    /// one this test used to exercise, and it was worth checking rather than
    /// assuming: confirmed manually first (round 12, direct simulator
    /// check) that `.onAppear` does still fire on a tab switch back, not
    /// only on a stack pop — `TabView`'s per-tab content does not skip
    /// `.onAppear` just because the tab, not a push, is what brought it back
    /// on screen. This test is that finding pinned as a regression guard.
    @MainActor
    func testSnoozeFromContactDetailReflectsOnReturnToOverdue() {
        let app = launchToOverdue()
        let subtitle = app.descendants(matching: .any)["screen.overdue"]
            .descendants(matching: .staticText).firstMatch
        XCTAssertTrue(subtitle.waitForExistence(timeout: 10))
        let subtitleBefore = subtitle.label

        // Pick whichever contact is currently first on Overdue — its exact
        // identity doesn't matter, only that it starts overdue so a snooze
        // changes the subtitle's count.
        let overdueRow = app.descendants(matching: .any)
            .matching(identifier: "overdue.row")
            .firstMatch
        XCTAssertTrue(overdueRow.waitForExistence(timeout: 10))
        let targetName = String(overdueRow.label.split(separator: ",").first ?? Substring(overdueRow.label))

        openContactDetail(named: targetName, fromTabIdentifier: "screen.overdue", in: app)
        let snooze = app.descendants(matching: .any)["contact-detail.snooze"]
        XCTAssertTrue(snooze.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntilLiveAndHittable(snooze))
        activate(snooze, attempt: 0)

        navigateToTab(named: "Overdue", from: "screen.contact-detail", to: "screen.overdue", in: app)

        XCTAssertTrue(subtitle.waitForExistence(timeout: 10))
        // Something changed: `.onAppear` reloaded and the snoozed contact's
        // row is no longer counted. The exact count depends on the mock
        // fixture's other overdue contacts, so this asserts the subtitle
        // actually moved rather than pinning a specific number.
        XCTAssertNotEqual(
            subtitle.label,
            subtitleBefore,
            "Overdue's subtitle should reflect the Detail-side snooze after switching tabs back,"
                + " not the stale pre-snooze count."
        )
    }
}
