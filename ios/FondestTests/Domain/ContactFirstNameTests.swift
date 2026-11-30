import Foundation
import Testing
@testable import Fondest

/// TF-12 (§9 contract 5): notification copy names a person by
/// `Contact.firstName`, the trimmed given name, else the display name.
struct ContactFirstNameTests {
    @Test(
        "First name is the trimmed given name, else the display name",
        arguments: [
            ("Leia", "Leia Organa", "Leia"),
            (" Leia ", " Leia  Organa", "Leia"),
            ("", "Leia Organa", "Leia Organa"),
            ("  ", "   Organa", "   Organa"),
            ("", "+15555550100", "+15555550100"),
        ]
    )
    func firstNameIsTheGivenNameElseTheDisplayName(given: String, display: String, expected: String) {
        let contact = Contact(systemContactRef: "first-name", displayName: display, givenName: given)

        #expect(contact.firstName == expected)
    }

    @Test("A contact made without a given name stores an empty one")
    func givenNameDefaultsToEmpty() {
        let contact = Contact(systemContactRef: "first-name-default", displayName: "Leia Organa")

        #expect(contact.givenName.isEmpty)
        #expect(contact.firstName == "Leia Organa")
    }
}
