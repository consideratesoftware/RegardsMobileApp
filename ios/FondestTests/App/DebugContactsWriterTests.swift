import Foundation
import Testing
@testable import Regards

/// TF-09: the in-memory writer the UI tests use. `=fails` throws on save and
/// leaves the card as it was, so the form's failed-save test sees a real
/// failure without touching the simulator's address book.
struct DebugContactsWriterTests {
    private static let contact = Contact(
        systemContactRef: "debug-leia", displayName: "Leia Organa",
        preferredChannel: .sms, preferredChannelValue: "+15551230001")

    @Test("A scripted failure throws and keeps the card; a working writer saves")
    func scriptedFailureThrowsAndKeepsTheCard() async throws {
        #expect(DebugContactsWriter.Mode(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "fails"]) == .fails)
        #expect(DebugContactsWriter.Mode(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "denied"]) == .denied)
        #expect(DebugContactsWriter.Mode(environment: ["REGARDS_UI_TEST_CONTACTS_WRITE": "slow"]) == .slow)
        #expect(DebugContactsWriter.Mode(environment: [:]) == .works)

        let failing = DebugContactsWriter(mode: .fails)
        await failing.seed(from: Self.contact)
        let before = try #require(try await failing.fetchCard(identifier: "debug-leia"))
        #expect(before.givenName == "Leia")
        #expect(before.familyName == "Organa")
        #expect(before.phones.map(\.value) == ["+15551230001"])

        await #expect(throws: ContactsWriteError.saveFailed) {
            _ = try await failing.save(identifier: "debug-leia", edit: ContactCardEdit(givenName: "Ben"))
        }
        #expect(try await failing.fetchCard(identifier: "debug-leia") == before)

        let working = DebugContactsWriter(mode: .works)
        await working.seed(from: Self.contact)
        let saved = try await working.save(
            identifier: "debug-leia", edit: ContactCardEdit(givenName: "Ben", phones: [.add(value: "+15550000001")]))
        #expect(saved.givenName == "Ben")
        #expect(saved.phones.count == 2)
        #expect(saved.phones.allSatisfy { $0.id != nil })
        #expect(try await working.fetchCard(identifier: "debug-leia") == saved)
    }
}
