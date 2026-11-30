import Foundation
import Testing

/// The app declares the one URL scheme it queries (§8): Discord. Every other
/// channel is a universal https link or a system scheme.
struct InfoPlistTests {
    @Test("LSApplicationQueriesSchemes holds only discord")
    func queriesOnlyDiscord() {
        let schemes = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String]
        #expect(schemes == ["discord"])
    }

    /// TF-09 and TF-12 (R17): the Contacts prompt says the app edits contacts
    /// and reads birthdays and dates, and names no app (a rename is pending).
    @Test("The Contacts purpose string mentions editing, birthdays and dates, and names no app")
    func contactsPurposeMentionsBirthdaysAndDates() throws {
        let purpose = try #require(Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription") as? String)
        #expect(purpose.contains("edit"))
        #expect(purpose.contains("only the fields you change"))
        #expect(purpose.contains("birthdays"))
        #expect(purpose.contains("other dates"))
        #expect(!purpose.contains("Fondest"))
    }

    /// TF-12 (R17): full access is the only level that reads events. The
    /// string says what is read and that nothing is written.
    @Test("The Calendar purpose string is specific and read-only")
    func calendarPurposeIsSpecificAndReadOnly() throws {
        let key = "NSCalendarsFullAccessUsageDescription"
        let purpose = try #require(Bundle.main.object(forInfoDictionaryKey: key) as? String)
        #expect(purpose.contains("birthdays"))
        #expect(purpose.contains("never adds or changes"))
        #expect(!purpose.contains("Fondest"))
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSCalendarsWriteOnlyAccessUsageDescription") == nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSCalendarsUsageDescription") == nil)
    }
}
