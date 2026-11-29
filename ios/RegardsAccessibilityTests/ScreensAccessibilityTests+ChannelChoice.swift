import XCTest

/// TF-09 (R58): the channel card's Change button on Contact Detail and the
/// sheet it opens, on the mock runtime. The mock cast stores no phone or
/// email arrays, so the sheet offers Use default and In person. Contact
/// Detail's content is a plain `VStack`, so the Open button is in the tree
/// whether or not it is scrolled into view.
extension ScreensAccessibilityTests {

    private static let channelChangeIdentifier = "contact-detail.channel-change"
    private static let channelCancelIdentifier = "contact-detail.channel-choice-cancel"

    @MainActor
    private func openChannelChoice(in app: XCUIApplication) {
        let change = app.buttons[Self.channelChangeIdentifier]
        XCTAssertTrue(change.waitForExistence(timeout: 10), "The channel card should offer Change.")
        for _ in 0..<6 where !change.isHittable {
            app.descendants(matching: .any)["screen.contact-detail"].swipeUp()
        }
        // A sheet over Contact Detail never hides it, so `navigate(...)`
        // doesn't fit. Bounded retries, like the Log other picker test.
        let cancel = app.descendants(matching: .any)[Self.channelCancelIdentifier]
        for attempt in 0..<3 {
            guard waitUntilLiveAndHittable(change) else { continue }
            activate(change, attempt: attempt)
            if cancel.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(cancel.exists, "Change should open the channel sheet.")
    }

    @MainActor
    func testChannelChoiceSheetPassesAudit() throws {
        let app = launchToContactDetailFromContacts()
        openChannelChoice(in: app)
        let useDefault = app.buttons["contact-detail.channel-choice.default"]
        XCTAssertTrue(useDefault.waitForExistence(timeout: 5))
        XCTAssertTrue(useDefault.isSelected, "A derived channel should select Use default.")
        XCTAssertTrue(app.buttons["contact-detail.channel-choice.in_person"].exists)
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)

        let cancel = app.descendants(matching: .any)[Self.channelCancelIdentifier]
        XCTAssertTrue(waitUntilLiveAndHittable(cancel))
        activate(cancel, attempt: 0)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testChoosingInPersonHidesTheOpenButton() throws {
        let app = launchToContactDetailFromContacts()
        let open = app.buttons["contact-detail.open-channel"]
        XCTAssertTrue(open.waitForExistence(timeout: 10), "The seeded contact should start with an Open button.")

        openChannelChoice(in: app)
        let inPerson = app.buttons["contact-detail.channel-choice.in_person"]
        XCTAssertTrue(waitUntilLiveAndHittable(inPerson))
        activate(inPerson, attempt: 0)
        let cancel = app.descendants(matching: .any)[Self.channelCancelIdentifier]
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), "A pick should close the sheet.")

        let summary = app.descendants(matching: .any)["contact-detail.channel-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        let readsInPerson = NSPredicate(format: "label BEGINSWITH 'In person'")
        let summaryUpdated = expectation(for: readsInPerson, evaluatedWith: summary)
        wait(for: [summaryUpdated], timeout: 10)
        XCTAssertTrue(open.waitForNonExistence(timeout: 10), "In person has no app to open.")

        openChannelChoice(in: app)
        XCTAssertTrue(inPerson.waitForExistence(timeout: 5))
        XCTAssertTrue(inPerson.isSelected, "The chosen channel should be selected when the sheet reopens.")
        let useDefault = app.buttons["contact-detail.channel-choice.default"]
        XCTAssertTrue(waitUntilLiveAndHittable(useDefault))
        activate(useDefault, attempt: 0)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        XCTAssertTrue(open.waitForExistence(timeout: 10), "Use default should bring the Open button back.")
    }
}
