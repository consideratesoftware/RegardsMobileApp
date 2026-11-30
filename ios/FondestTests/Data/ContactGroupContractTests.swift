import Foundation
import GRDB
import Testing
@testable import Regards

/// TF-10 group writes on both backends: `merge(_:memberIds:)`, `delete(id:)`
/// and the skipped-suggestion keys. A merge moves only `contactGroupId`
/// (MUST 3's write side: no interaction date moves without an interaction).
struct ContactGroupContractTests {

    private static func group(_ id: UUID, primary: UUID, name: String = "Contract merge") -> ContactGroup {
        ContactGroup(
            id: id, displayName: name, primaryContactId: primary,
            createdAt: Date(timeIntervalSince1970: 1_800_000_000), createdBy: .suggestionAccepted
        )
    }

    /// Stores active, ungrouped cards for `seeds` and returns them as stored.
    private static func cards(
        _ repositories: RepositoryContractRepositories, _ seeds: [Int]
    ) async throws -> [Contact] {
        var stored: [Contact] = []
        for seed in seeds {
            let contact = contractContact(id: try contractUUID(seed), suffix: "group-merge-\(seed)", tracked: true)
            try await repositories.contacts.upsert(contact)
            stored.append(try #require(try await repositories.contacts.fetch(id: contact.id)))
        }
        return stored
    }

    private static func withGroup(_ contact: Contact, _ groupId: UUID?) -> Contact {
        var copy = contact
        copy.contactGroupId = groupId
        return copy
    }

    @Test(
        "merge stores the group and sets each card's group, nothing else",
        arguments: RepositoryContractBackend.allCases
    )
    func mergeWritesTheGroupAndItsMembers(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let cards = try await Self.cards(repositories, [801, 802])
        let group = Self.group(try contractUUID(803), primary: cards[0].id)

        try await repositories.groups.merge(group, memberIds: cards.map(\.id))

        #expect(try await repositories.groups.fetch(id: group.id) == group)
        let members = try await repositories.contacts.fetchMembers(ofGroup: group.id)
        #expect(Set(members.map(\.id)) == Set(cards.map(\.id)))
        for card in cards {
            #expect(try await repositories.contacts.fetch(id: card.id) == Self.withGroup(card, group.id))
        }
    }

    @Test("merge moves a card out of its old group", arguments: RepositoryContractBackend.allCases)
    func mergeMovesACardFromAnotherGroup(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let cards = try await Self.cards(repositories, [811, 812, 813])
        let first = Self.group(try contractUUID(814), primary: cards[0].id)
        let second = Self.group(try contractUUID(815), primary: cards[2].id)
        try await repositories.groups.merge(first, memberIds: [cards[0].id, cards[1].id])

        try await repositories.groups.merge(second, memberIds: [cards[2].id, cards[1].id])

        #expect(try await repositories.contacts.fetchMembers(ofGroup: first.id).map(\.id) == [cards[0].id])
        let moved = try await repositories.contacts.fetchMembers(ofGroup: second.id)
        #expect(Set(moved.map(\.id)) == [cards[1].id, cards[2].id])
        #expect(try await repositories.groups.fetch(id: first.id) == first)
    }

    enum Unavailable: String, CaseIterable, Sendable { case missing, archived }

    @Test(
        "merge refuses a missing or archived card and writes nothing",
        arguments: RepositoryContractBackend.allCases, Unavailable.allCases
    )
    func mergeRefusesAMissingOrArchivedCardAndWritesNothing(
        backend: RepositoryContractBackend, card: Unavailable
    ) async throws {
        let repositories = try backend.makeRepositories()
        let cards = try await Self.cards(repositories, [821, 822, 823])
        let existing = Self.group(try contractUUID(824), primary: cards[0].id)
        try await repositories.groups.merge(existing, memberIds: [cards[0].id, cards[1].id])
        var badId = try contractUUID(825)
        if card == .archived {
            badId = cards[2].id
            try await repositories.contacts.archive(id: badId, at: Date(timeIntervalSince1970: 1_800_000_100))
        }
        let before = try await repositories.contacts.fetchAll()
        let renamed = Self.group(existing.id, primary: cards[0].id, name: "Renamed")
        let fresh = Self.group(try contractUUID(826), primary: cards[0].id)

        await #expect(throws: ContactGroupWriteError.memberUnavailable) {
            try await repositories.groups.merge(renamed, memberIds: [cards[0].id, badId])
        }
        await #expect(throws: ContactGroupWriteError.memberUnavailable) {
            try await repositories.groups.merge(fresh, memberIds: [cards[0].id, cards[1].id, badId])
        }

        #expect(try await repositories.groups.fetch(id: existing.id) == existing)
        #expect(try await repositories.groups.fetch(id: fresh.id) == nil)
        let after = try await repositories.contacts.fetchAll()
        #expect(Set(after) == Set(before))
    }

    @Test("merge needs 2 distinct cards and the primary among them", arguments: RepositoryContractBackend.allCases)
    func mergeNeedsTwoCardsAndThePrimary(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let cards = try await Self.cards(repositories, [831, 832, 833])
        let group = Self.group(try contractUUID(834), primary: cards[0].id)
        let before = try await repositories.contacts.fetchAll()

        for ids in [[cards[0].id], [cards[0].id, cards[0].id], [cards[1].id, cards[2].id]] {
            await #expect(throws: ContactGroupWriteError.memberUnavailable) {
                try await repositories.groups.merge(group, memberIds: ids)
            }
        }

        #expect(try await repositories.groups.fetch(id: group.id) == nil)
        #expect(Set(try await repositories.contacts.fetchAll()) == Set(before))
    }

    @Test("delete clears every member, archived ones too", arguments: RepositoryContractBackend.allCases)
    func deleteClearsEveryMember(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        let cards = try await Self.cards(repositories, [841, 842, 843])
        let group = Self.group(try contractUUID(844), primary: cards[0].id)
        try await repositories.groups.merge(group, memberIds: cards.map(\.id))
        try await repositories.contacts.archive(id: cards[2].id, at: Date(timeIntervalSince1970: 1_800_000_100))

        try await repositories.groups.delete(id: group.id)

        #expect(try await repositories.groups.fetch(id: group.id) == nil)
        #expect(try await repositories.contacts.fetchMembers(ofGroup: group.id).isEmpty)
        for card in cards {
            #expect(try await repositories.contacts.fetch(id: card.id)?.contactGroupId == nil)
        }
    }

    @Test("Skipped pair keys persist, and skipping again keeps one key", arguments: RepositoryContractBackend.allCases)
    func dismissedPairsPersistAndAreIdempotent(backend: RepositoryContractBackend) async throws {
        let repositories = try backend.makeRepositories()
        #expect(try await repositories.groups.dismissedPairKeys().isEmpty)

        try await repositories.groups.dismissPair("a|b", at: Date(timeIntervalSince1970: 1_800_000_000))
        try await repositories.groups.dismissPair("a|b", at: Date(timeIntervalSince1970: 1_800_000_500))
        try await repositories.groups.dismissPair("c|d", at: Date(timeIntervalSince1970: 1_800_000_000))

        #expect(try await repositories.groups.dismissedPairKeys() == ["a|b", "c|d"])
        #expect(try await repositories.groups.dismissedPairKeys() == ["a|b", "c|d"])
    }

    /// The `ContactTrackingContractTests` trigger pattern: any write to a
    /// Contact column other than `contactGroupId`, any insert and any delete
    /// aborts. A merge that moves a card from another group and the group
    /// delete must both succeed, so neither touches another column.
    @Test("GRDB merge and delete set only contactGroupId")
    func mergeChangesOnlyContactGroupId() async throws {
        let dbQueue = try DatabaseFactory.makeInMemoryDatabase()
        let repositories = GRDBRepositories(dbQueue: dbQueue)
        var originals: [Contact] = []
        for seed in [851, 852, 853] {
            let contact = contractContact(id: try contractUUID(seed), suffix: "group-scope-\(seed)", tracked: true)
            try await repositories.contacts.upsert(contact)
            originals.append(try #require(try await repositories.contacts.fetch(id: contact.id)))
        }
        let old = Self.group(try contractUUID(854), primary: originals[1].id)
        try await repositories.groups.merge(old, memberIds: [originals[1].id, originals[2].id])

        try await dbQueue.write { db in
            let others = try Row.fetchAll(db, sql: "PRAGMA table_info(Contact)")
                .map { $0["name"] as String }
                .filter { $0 != "contactGroupId" }
            #expect(others.count > 10)
            let columns = (others + ["rowid", "_rowid_", "oid"]).map { "\"\($0)\"" }.joined(separator: ", ")
            try db.execute(sql: """
                CREATE TRIGGER main.groupScopeUpdate BEFORE UPDATE OF \(columns) ON Contact
                BEGIN SELECT RAISE(ABORT, 'group-scope:update'); END
                """)
            try db.execute(sql: """
                CREATE TRIGGER main.groupScopeInsert BEFORE INSERT ON Contact
                BEGIN SELECT RAISE(ABORT, 'group-scope:insert'); END
                """)
            try db.execute(sql: """
                CREATE TRIGGER main.groupScopeDelete BEFORE DELETE ON Contact
                BEGIN SELECT RAISE(ABORT, 'group-scope:delete'); END
                """)
        }
        // The trigger must bite, so a trigger that doesn't fails here.
        do {
            try await dbQueue.write { db in try db.execute(sql: "UPDATE Contact SET displayName = displayName") }
            Issue.record("Expected the update trigger to refuse a displayName write")
        } catch let error as DatabaseError {
            #expect(error.message == "group-scope:update")
        }

        let group = Self.group(try contractUUID(855), primary: originals[0].id)
        try await repositories.groups.merge(group, memberIds: [originals[0].id, originals[1].id])
        for (card, groupId) in zip(originals, [group.id, group.id, old.id]) {
            #expect(try await repositories.contacts.fetch(id: card.id) == Self.withGroup(card, groupId))
        }

        try await repositories.groups.delete(id: group.id)
        try await repositories.groups.delete(id: old.id)
        for card in originals {
            #expect(try await repositories.contacts.fetch(id: card.id) == Self.withGroup(card, nil))
        }
    }
}
