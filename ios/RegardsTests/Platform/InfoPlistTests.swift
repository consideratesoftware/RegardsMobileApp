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
}
