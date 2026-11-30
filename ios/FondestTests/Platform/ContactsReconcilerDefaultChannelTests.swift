import Foundation
import Testing
@testable import Fondest

/// TF-08 slice 3 (R58): the reconciler's insert path uses the given default,
/// and value re-derivation covers every phone channel and FaceTime.
struct ContactsReconcilerDefaultChannelTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func repo() throws -> any ContactRepository {
        GRDBRepositories(dbQueue: try DatabaseFactory.makeInMemoryDatabase()).contacts
    }

    @Test("A new contact is inserted under the given default channel")
    func insertUsesTheGivenDefault() async throws {
        let repo = try repo()
        let source = MutableContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "n-1", givenName: "New", familyName: "Person",
                          phoneNumbers: ["+15555550900"], emailAddresses: []),
        ])
        let reconciler = ContactsReconciler(source: source, repo: repo, defaultChannel: .signal, clock: { Self.now })

        _ = try await reconciler.reconcile()

        let stored = try #require(try await repo.fetchAll().first)
        #expect(stored.preferredChannel == .signal)
        #expect(stored.preferredChannelValue == "+15555550900")
    }

    @Test("A Text contact's value is re-derived when its phone leaves")
    func smsValueIsRederivedWhenThePhoneLeaves() async throws {
        let repo = try repo()
        let existing = Contact(
            systemContactRef: "s-1", displayName: "Sms Person", preferredChannel: .sms,
            preferredChannelValue: "+15555550901", phoneNumbers: ["+15555550901"], emailAddresses: [])
        try await repo.upsert(existing)
        let source = MutableContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "s-1", givenName: "Sms", familyName: "Person",
                          phoneNumbers: ["+15555550902"], emailAddresses: []),
        ])
        let reconciler = ContactsReconciler(source: source, repo: repo, clock: { Self.now })

        _ = try await reconciler.reconcile()

        let reloaded = try #require(try await repo.fetch(id: existing.id))
        #expect(reloaded.preferredChannel == .sms)
        #expect(reloaded.preferredChannelValue == "+15555550902")
    }

    @Test("A FaceTime contact whose email is still present is unchanged after 2 passes")
    func facetimeEmailValueIsKeptAcrossPasses() async throws {
        let repo = try repo()
        let existing = Contact(
            systemContactRef: "f-1", displayName: "Face Time", givenName: "Face", preferredChannel: .facetime,
            preferredChannelValue: "ft@example.com", phoneNumbers: [], emailAddresses: ["ft@example.com"])
        try await repo.upsert(existing)
        let source = MutableContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "f-1", givenName: "Face", familyName: "Time",
                          phoneNumbers: [], emailAddresses: ["ft@example.com"]),
        ])
        let reconciler = ContactsReconciler(source: source, repo: repo, clock: { Self.now })

        let first = try await reconciler.reconcile()
        let second = try await reconciler.reconcile()

        #expect(first == .init(unchanged: 1))
        #expect(second == .init(unchanged: 1))
        #expect(try await repo.fetch(id: existing.id)?.preferredChannelValue == "ft@example.com")
    }

    @Test("A FaceTime contact whose stored value left re-derives a phone, then an email")
    func facetimeValueIsRederivedWhenItLeaves() async throws {
        let repo = try repo()
        let existing = Contact(
            systemContactRef: "f-2", displayName: "Face Two", preferredChannel: .facetime,
            preferredChannelValue: "old@example.com", phoneNumbers: [], emailAddresses: ["old@example.com"])
        try await repo.upsert(existing)
        let source = MutableContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "f-2", givenName: "Face", familyName: "Two",
                          phoneNumbers: [], emailAddresses: ["new@example.com"]),
        ])
        let reconciler = ContactsReconciler(source: source, repo: repo, clock: { Self.now })

        _ = try await reconciler.reconcile()

        #expect(try await repo.fetch(id: existing.id)?.preferredChannelValue == "new@example.com")
    }
}
