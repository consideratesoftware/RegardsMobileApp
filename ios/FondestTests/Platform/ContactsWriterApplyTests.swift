import Contacts
import Foundation
import Testing
@testable import Regards

/// TF-09 (§7 write-back): `CNContactsWriter.apply` writes an edit onto a
/// `CNMutableContact` with the same rule the Domain tests prove, reusing
/// every untouched `CNLabeledValue`. The contact is built in memory, so no
/// Contacts permission is needed.
struct ContactsWriterApplyTests {
    private struct Fixture {
        let contact: CNMutableContact
        let mobile: CNLabeledValue<CNPhoneNumber>
        let work: CNLabeledValue<CNPhoneNumber>
        let email: CNLabeledValue<NSString>
    }

    private static func fixture() -> Fixture {
        let contact = CNMutableContact()
        contact.givenName = "Leia"
        contact.familyName = "Organa"
        let mobile = CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+15551230001"))
        let work = CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "+15551230002"))
        let email = CNLabeledValue(label: CNLabelHome, value: "leia@example.com" as NSString)
        contact.phoneNumbers = [mobile, work]
        contact.emailAddresses = [email]
        return Fixture(contact: contact, mobile: mobile, work: work, email: email)
    }

    @Test("A phone edit changes only that phone and keeps every other value object")
    func applyWritesOnlyEditedProperties() {
        let fixture = Self.fixture()
        let edit = ContactCardEdit(phones: [.change(id: fixture.mobile.identifier, value: "+15559990000")])

        CNContactsWriter.apply(edit, to: fixture.contact)

        #expect(fixture.contact.givenName == "Leia")
        #expect(fixture.contact.familyName == "Organa")
        #expect(fixture.contact.emailAddresses.count == 1)
        #expect(fixture.contact.emailAddresses[0] === fixture.email)
        #expect(fixture.contact.phoneNumbers.count == 2)
        let edited = fixture.contact.phoneNumbers[0]
        #expect(edited.identifier == fixture.mobile.identifier)
        #expect(edited.label == CNLabelPhoneNumberMobile)
        #expect(edited.value.stringValue == "+15559990000")
        #expect(fixture.contact.phoneNumbers[1] === fixture.work)
    }

    @Test("An added phone gets the mobile label, and an added email the home label")
    func addedPhoneGetsTheMobileLabel() {
        let fixture = Self.fixture()
        let edit = ContactCardEdit(phones: [.add(value: "+15550000001")], emails: [.add(value: "han@example.com")])

        CNContactsWriter.apply(edit, to: fixture.contact)

        #expect(fixture.contact.phoneNumbers.count == 3)
        #expect(fixture.contact.phoneNumbers[0] === fixture.mobile)
        #expect(fixture.contact.phoneNumbers[1] === fixture.work)
        #expect(fixture.contact.phoneNumbers[2].label == CNLabelPhoneNumberMobile)
        #expect(fixture.contact.phoneNumbers[2].value.stringValue == "+15550000001")
        #expect(fixture.contact.emailAddresses.count == 2)
        #expect(fixture.contact.emailAddresses[1].label == CNLabelHome)
        #expect(fixture.contact.emailAddresses[1].value as String == "han@example.com")
    }

    @Test("A phone added elsewhere since the form loaded is kept")
    func entryAddedElsewhereIsKept() {
        let fixture = Self.fixture()
        // The form loaded only `mobile`; `work` is on the fresh read too.
        let edit = ContactCardEdit(phones: [.change(id: fixture.mobile.identifier, value: "+15559990000")])
        let addedElsewhere = CNLabeledValue(label: CNLabelHome, value: CNPhoneNumber(stringValue: "+15551230003"))
        fixture.contact.phoneNumbers.append(addedElsewhere)

        CNContactsWriter.apply(edit, to: fixture.contact)

        #expect(fixture.contact.phoneNumbers.map(\.identifier)
            == [fixture.mobile.identifier, fixture.work.identifier, addedElsewhere.identifier])
        #expect(fixture.contact.phoneNumbers[2] === addedElsewhere)
    }

    @Test("A change to a phone deleted elsewhere is appended as a new mobile number")
    func changedEntryDeletedElsewhereIsAppended() {
        let fixture = Self.fixture()
        let edit = ContactCardEdit(phones: [.change(id: fixture.mobile.identifier, value: "+15559990000")])
        fixture.contact.phoneNumbers = [fixture.work]

        CNContactsWriter.apply(edit, to: fixture.contact)

        #expect(fixture.contact.phoneNumbers.count == 2)
        #expect(fixture.contact.phoneNumbers[0] === fixture.work)
        #expect(fixture.contact.phoneNumbers[1].identifier != fixture.mobile.identifier)
        #expect(fixture.contact.phoneNumbers[1].label == CNLabelPhoneNumberMobile)
        #expect(fixture.contact.phoneNumbers[1].value.stringValue == "+15559990000")
    }

    @Test("A Contacts authorization error maps to access off")
    func cnAuthorizationErrorMapsToAccessOff() {
        #expect(ContactsWriteError(mapping: CNError(.authorizationDenied)) == .accessOff(.denied))
        let bridged = NSError(domain: CNErrorDomain, code: CNError.Code.authorizationDenied.rawValue)
        #expect(ContactsWriteError(mapping: bridged) == .accessOff(.denied))
    }

    @Test("A missing record maps to contact not found, and any other error to save failed")
    func missingRecordMapsToContactNotFound() {
        #expect(ContactsWriteError(mapping: CNError(.recordDoesNotExist)) == .contactNotFound)
        #expect(ContactsWriteError(mapping: CNError(.recordIdentifierInvalid)) == .contactNotFound)
        #expect(ContactsWriteError(mapping: CNError(.validationMultipleErrors)) == .saveFailed)
        #expect(ContactsWriteError(mapping: CocoaError(.fileNoSuchFile)) == .saveFailed)
        #expect(ContactsWriteError(mapping: ContactsWriteError.contactNotFound) == .contactNotFound)
    }
}
