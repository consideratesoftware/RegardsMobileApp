import Foundation
import Testing
@testable import Regards

/// `ContactGrouping` (TF-10, ARCHITECTURE.md §7 "Scheduling under virtual
/// merges"): who a group's face is, which cards it absorbs, its family, its
/// anchor and the cards' order.
struct ContactGroupingTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)
    private static let day: TimeInterval = 86_400

    private static func card(
        _ name: String,
        group: UUID? = nil,
        lastInteractedDaysAgo: Double? = nil,
        createdDaysAgo: Double = 100,
        archived: Bool = false
    ) -> Contact {
        Contact(
            systemContactRef: "grouping-\(name)-\(UUID().uuidString)",
            displayName: name,
            tracked: true,
            cadenceDays: 14,
            lastInteractedAt: lastInteractedDaysAgo.map { base.addingTimeInterval(-$0 * day) },
            contactGroupId: group,
            createdAt: base.addingTimeInterval(-createdDaysAgo * day),
            archivedAt: archived ? base : nil
        )
    }

    private static func group(_ id: UUID, primary: Contact) -> ContactGroup {
        ContactGroup(id: id, displayName: primary.displayName, primaryContactId: primary.id, createdAt: base)
    }

    @Test("The primary is the face, and the other active cards are absorbed")
    func primaryIsTheFaceAndOthersAreAbsorbed() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId)
        let mother = Self.card("Mother", group: groupId)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother])

        #expect(grouping.faceId(of: mom.id) == mom.id)
        #expect(grouping.faceId(of: mother.id) == mom.id)
        #expect(!grouping.isAbsorbed(mom.id))
        #expect(grouping.isAbsorbed(mother.id))
        #expect(Set(grouping.family(of: mother.id)) == [mom.id, mother.id])
        #expect(grouping.family(of: mom.id) == grouping.family(of: mother.id))
    }

    @Test("A group whose primary is archived has no face, and each card stands alone")
    func archivedPrimaryLeavesAFacelessGroup() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, archived: true)
        let mother = Self.card("Mother", group: groupId, lastInteractedDaysAgo: 3)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother])

        #expect(grouping.faceId(of: mother.id) == mother.id)
        #expect(!grouping.isAbsorbed(mother.id))
        #expect(grouping.family(of: mother.id) == [mother.id])
        #expect(grouping.cards(of: mother.id) == [mother])
        #expect(grouping.cards(of: mom.id).isEmpty)
    }

    @Test("A group whose primary now belongs to another group has no face")
    func primaryInAnotherGroupLeavesAFacelessGroup() {
        let groupId = UUID()
        let otherGroupId = UUID()
        let mom = Self.card("Mom", group: otherGroupId)
        let mother = Self.card("Mother", group: groupId)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother])

        #expect(grouping.faceId(of: mother.id) == mother.id)
        #expect(!grouping.isAbsorbed(mother.id))
        #expect(grouping.family(of: mother.id) == [mother.id])
        #expect(grouping.faceId(of: mom.id) == mom.id)
    }

    @Test("An archived member is not in the family and adds nothing to the anchor")
    func archivedMemberIsNotFamily() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 20)
        let old = Self.card("Mom old", group: groupId, lastInteractedDaysAgo: 1, archived: true)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, old])

        #expect(grouping.family(of: mom.id) == [mom.id])
        #expect(!grouping.isAbsorbed(old.id))
        #expect(grouping.anchor(of: mom) == Self.base.addingTimeInterval(-20 * Self.day))
    }

    @Test("The face's anchor is the latest interaction across its family, untracked cards too")
    func faceAnchorIsTheMemberMax() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 20)
        var mother = Self.card("Mother", group: groupId, lastInteractedDaysAgo: 3)
        mother.tracked = false
        mother.cadenceDays = nil
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother])

        #expect(grouping.anchor(of: mom) == Self.base.addingTimeInterval(-3 * Self.day))
        // An absorbed card keeps its own anchor.
        #expect(grouping.anchor(of: mother) == Self.base.addingTimeInterval(-3 * Self.day))
        // The passed value stands in for the face's stored copy.
        var fresher = mom
        fresher.lastInteractedAt = Self.base
        #expect(grouping.anchor(of: fresher) == Self.base)
    }

    @Test("With no interaction on any card, the face's anchor is the face's createdAt")
    func faceAnchorFallsBackToThePrimarysCreatedAt() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, createdDaysAgo: 10)
        let mother = Self.card("Mother", group: groupId, createdDaysAgo: 400)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother])

        #expect(grouping.anchor(of: mom) == Self.base.addingTimeInterval(-10 * Self.day))
    }

    @Test("An ungrouped card is its own face, family and anchor")
    func ungroupedCardIsUnchanged() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId)
        let mother = Self.card("Mother", group: groupId)
        let alone = Self.card("Alone", lastInteractedDaysAgo: 5)
        let never = Self.card("Never", createdDaysAgo: 30)
        let grouping = ContactGrouping(
            groups: [Self.group(groupId, primary: mom)], cards: [mom, mother, alone, never]
        )

        #expect(grouping.faceId(of: alone.id) == alone.id)
        #expect(!grouping.isAbsorbed(alone.id))
        #expect(grouping.family(of: alone.id) == [alone.id])
        #expect(grouping.cards(of: alone.id) == [alone])
        #expect(grouping.anchor(of: alone) == Self.base.addingTimeInterval(-5 * Self.day))
        #expect(grouping.anchor(of: never) == Self.base.addingTimeInterval(-30 * Self.day))
        let unknown = UUID()
        #expect(grouping.faceId(of: unknown) == unknown)
        #expect(grouping.family(of: unknown) == [unknown])
        #expect(grouping.cards(of: unknown).isEmpty)
    }

    @Test("cards(of:) lists the face first, then by name, and a repeated card once")
    func cardsListTheFaceFirstThenByName() {
        let groupId = UUID()
        let zed = Self.card("Zed", group: groupId)
        let bea = Self.card("Bea", group: groupId)
        let ann = Self.card("Ann", group: groupId)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: zed)], cards: [ann, zed, bea, zed])

        #expect(grouping.cards(of: bea.id).map(\.displayName) == ["Zed", "Ann", "Bea"])
        #expect(grouping.family(of: ann.id) == [zed.id, ann.id, bea.id])
    }
}
