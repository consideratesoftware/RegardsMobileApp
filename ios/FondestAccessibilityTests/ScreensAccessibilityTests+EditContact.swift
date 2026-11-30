import XCTest

/// TF-09 (R13, R17): the Edit Contact form on the mock runtime. Saves go to
/// the in-memory DEBUG writer, never the simulator's address book.
/// `REGARDS_UI_TEST_CONTACTS_WRITE=denied` turns access off, `=fails`
/// makes every save fail, and `=slow` holds every save for 4 seconds.
extension ScreensAccessibilityTests {

    private static let contactName = "Leia Organa"

    @MainActor
    func openEditContact(environment: [String: String] = [:]) -> XCUIApplication {
        let app = launchToOverdue(extraLaunchEnvironment: environment)
        openContactDetail(named: Self.contactName, fromTabIdentifier: "screen.overdue", in: app)
        navigate(
            from: "screen.contact-detail",
            to: "screen.edit-contact",
            triggerDescription: "Edit",
            in: app
        ) {
            editButton(in: app)
        }
        return app
    }

    /// Replaces the text in `field`. A tap lands past the end of a short
    /// value, so deleting its length clears it.
    @MainActor
    func replaceText(in field: XCUIElement, with text: String) {
        XCTAssertTrue(waitUntilLiveAndHittable(field))
        field.tap()
        let current = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
    }

    /// Cancel, then Discard: back to Contact Detail.
    @MainActor
    func discardEdits(in app: XCUIApplication) {
        let cancel = app.navigationBars.buttons["edit-contact.cancel"]
        XCTAssertTrue(waitUntilLiveAndHittable(cancel, timeout: 10), "A changed form should offer Cancel.")
        cancel.tap()
        let discard = app.alerts.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10), "Cancel should ask before dropping the change.")
        discard.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["screen.contact-detail"].waitForExistence(timeout: 10),
            "Discard should return to Contact Detail."
        )
        XCTAssertTrue(app.descendants(matching: .any)["screen.edit-contact"].waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testEditContactSavesANameChange() throws {
        let app = openEditContact()
        assertEditForm(in: app, firstName: "Leia")
        replaceText(in: app.textFields["edit-contact.field-first"], with: "Bail")

        let save = app.navigationBars.buttons["edit-contact.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "A changed form should offer Save.")
        navigate(
            from: "screen.edit-contact",
            to: "screen.contact-detail",
            triggerDescription: "Save",
            in: app
        ) {
            save
        }
        XCTAssertTrue(
            app.staticTexts["Bail Organa"].waitForExistence(timeout: 10),
            "Contact Detail should show the saved name."
        )
    }

    @MainActor
    func testEditContactUnsavedChangesAsksBeforeLeaving() throws {
        let app = openEditContact()
        let back = app.navigationBars.buttons["Contact"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "A clean form keeps the standard Back button.")
        XCTAssertFalse(app.navigationBars.buttons["edit-contact.save"].exists, "A clean form has no Save.")

        let lastName = app.textFields["edit-contact.field-last"]
        replaceText(in: lastName, with: "Solo")
        let cancel = app.navigationBars.buttons["edit-contact.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Typing should show Cancel.")
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Cancel takes Back's place while the form is changed.")

        cancel.tap()
        let keepEditing = app.alerts.buttons["Keep editing"]
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 10), "Cancel should ask before dropping the change.")
        keepEditing.tap()
        XCTAssertTrue(keepEditing.waitForNonExistence(timeout: 10))
        XCTAssertEqual(lastName.value as? String, "Solo", "Keep editing keeps the typed text.")

        discardEdits(in: app)
        XCTAssertTrue(
            app.staticTexts[Self.contactName].waitForExistence(timeout: 10),
            "Discard should leave the old name."
        )
    }

    @MainActor
    func testEditContactAccessOffPassesAudit() throws {
        let app = openEditContact(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "denied"])
        let message = app.staticTexts["edit-contact.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "Contacts access is off, so changes can't be saved to Contacts.")
        XCTAssertTrue(app.buttons["edit-contact.open-settings"].exists, "Denied access should offer Open Settings.")
        XCTAssertFalse(app.textFields["edit-contact.field-first"].exists, "No form shows while access is off.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    @MainActor
    func testEditContactFailedSaveKeepsTyping() throws {
        let app = openEditContact(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "fails"])
        let firstName = app.textFields["edit-contact.field-first"]
        assertEditForm(in: app, firstName: "Leia")
        replaceText(in: firstName, with: "Bail")
        // Return ends editing, so the keyboard is gone before the audit.
        firstName.typeText("\n")

        let save = app.navigationBars.buttons["edit-contact.save"]
        XCTAssertTrue(waitUntilLiveAndHittable(save, timeout: 10))
        save.tap()
        let banner = app.staticTexts["edit-contact.save-failed"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "A failed save should show the banner.")
        XCTAssertEqual(banner.label, "Couldn't save to Contacts. Your changes are still here. Try again.")
        XCTAssertEqual(firstName.value as? String, "Bail", "A failed save keeps the typed text.")
        XCTAssertTrue(save.exists, "Save stays so the user can try again.")
        try app.performAccessibilityAudit(for: Self.structuralAuditCategories)
    }

    /// While a save runs, Close takes Cancel's place and leaves at once. The
    /// save still lands, and Contact Detail stays on screen (R13).
    @MainActor
    func testEditContactCloseWhileSavingLeaves() throws {
        let app = openEditContact(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "slow"])
        assertEditForm(in: app, firstName: "Leia")
        replaceText(in: app.textFields["edit-contact.field-first"], with: "Bail")

        let save = app.navigationBars.buttons["edit-contact.save"]
        XCTAssertTrue(waitUntilLiveAndHittable(save, timeout: 10))
        save.tap()
        let close = app.navigationBars.buttons["edit-contact.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 3), "A save in flight should offer Close.")
        XCTAssertEqual(close.label, "Close")
        XCTAssertTrue(close.isEnabled, "Close must work while the save runs.")
        XCTAssertFalse(app.navigationBars.buttons["edit-contact.cancel"].exists, "Close replaces Cancel.")
        close.tap()

        let detail = app.descendants(matching: .any)["screen.contact-detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 3), "Close should return to Contact Detail at once.")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Close never asks to discard text that is saving.")
        XCTAssertTrue(
            app.staticTexts["Bail Organa"].waitForExistence(timeout: 15),
            "The save should still land after Close."
        )
        XCTAssertTrue(detail.exists, "The finished save must not pop Contact Detail too.")
    }

    /// Add phone and Add email each add a row, and a typed number turns the
    /// form dirty so Save and Cancel appear. Discard then leaves nothing
    /// behind.
    @MainActor
    func testEditContactAddPhoneAndAddEmailAddRows() throws {
        let app = openEditContact()
        assertEditForm(in: app)
        let phoneRows = app.textFields.matching(
            NSPredicate(format: "identifier BEGINSWITH 'edit-contact.field-phone-'")
        )
        let emailRows = app.textFields.matching(
            NSPredicate(format: "identifier BEGINSWITH 'edit-contact.field-email-'")
        )
        let phonesBefore = phoneRows.count
        let emailsBefore = emailRows.count

        let addEmail = app.buttons["edit-contact.add-email"]
        for _ in 0..<6 where !addEmail.isHittable {
            app.descendants(matching: .any)["screen.edit-contact"].swipeUp()
        }
        XCTAssertTrue(waitUntilLiveAndHittable(addEmail))
        addEmail.tap()
        XCTAssertEqual(emailRows.count, emailsBefore + 1, "Add email should add one email row.")
        XCTAssertFalse(
            app.navigationBars.buttons["edit-contact.save"].exists,
            "A blank new row is not a change, so Save stays hidden.")

        let addPhone = app.buttons["edit-contact.add-phone"]
        for _ in 0..<6 where !addPhone.isHittable {
            app.descendants(matching: .any)["screen.edit-contact"].swipeDown()
        }
        XCTAssertTrue(waitUntilLiveAndHittable(addPhone))
        addPhone.tap()
        XCTAssertEqual(phoneRows.count, phonesBefore + 1, "Add phone should add one phone row.")

        let newRow = phoneRows.element(boundBy: phonesBefore)
        XCTAssertTrue(waitUntilLiveAndHittable(newRow))
        newRow.tap()
        newRow.typeText("5550001111")
        XCTAssertTrue(
            app.navigationBars.buttons["edit-contact.save"].waitForExistence(timeout: 10),
            "A typed number should offer Save.")
        discardEdits(in: app)
    }
}
