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

    /// TF-09: the Contacts prompt says the app edits contacts, and names no
    /// app (a rename is pending).
    @Test("The Contacts purpose string mentions editing and names no app")
    func contactsPurposeMentionsEditing() throws {
        let purpose = try #require(Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription") as? String)
        #expect(purpose.contains("edit"))
        #expect(purpose.contains("only the fields you change"))
        #expect(!purpose.contains("Regards"))
    }
}
