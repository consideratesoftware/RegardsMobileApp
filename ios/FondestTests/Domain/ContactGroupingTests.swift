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

    /// The primary was archived (deleted from iOS Contacts). The group stays
    /// one target under its earliest-created active card, and the archived
    /// primary's interaction still counts, so the group's cycle doesn't move
    /// earlier. Before this, each card stood alone on its own anchor.
    @Test("A group whose primary is archived keeps a face, and the primary's interaction still counts")
    func archivedPrimaryHandsTheFaceToTheEarliestCard() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 0, archived: true)
        let mother = Self.card("Mother", group: groupId, lastInteractedDaysAgo: 40, createdDaysAgo: 50)
        let mum = Self.card("Mum", group: groupId, lastInteractedDaysAgo: 60, createdDaysAgo: 80)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, mother, mum])

        #expect(grouping.faceId(of: mother.id) == mum.id)
        #expect(grouping.isAbsorbed(mother.id))
        #expect(!grouping.isAbsorbed(mum.id))
        #expect(grouping.cards(of: mother.id) == [mum, mother])
        #expect(grouping.cards(of: mom.id).isEmpty)
        #expect(!grouping.isAbsorbed(mom.id))
        #expect(grouping.anchor(of: mum) == Self.base)
    }

    /// The tracked primary was archived. The earliest card is untracked, so
    /// it can't carry the group's reminders; the face goes to the tracked
    /// card. Before the fix the untracked card was the face, the tracked one
    /// was absorbed, and the group got no reminder at all.
    @Test("A fallback face prefers a tracked card over an earlier untracked one")
    func fallbackFacePrefersATrackedCard() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, archived: true)
        var untracked = Self.card("B", group: groupId, createdDaysAgo: 90)
        untracked.tracked = false
        let tracked = Self.card("C", group: groupId, createdDaysAgo: 10)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, untracked, tracked])

        #expect(grouping.faceId(of: untracked.id) == tracked.id)
        #expect(!grouping.isAbsorbed(tracked.id))
        #expect(grouping.isAbsorbed(untracked.id))
    }

    @Test("A fallback face with a createdAt tie goes to the smaller id")
    func fallbackFaceTieGoesToTheSmallerId() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, archived: true)
        let first = Self.card("B", group: groupId, createdDaysAgo: 10)
        let second = Self.card("A", group: groupId, createdDaysAgo: 10)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, first, second])
        let smaller = first.id.uuidString < second.id.uuidString ? first.id : second.id

        #expect(grouping.faceId(of: first.id) == smaller)
        #expect(grouping.faceId(of: second.id) == smaller)
    }

    @Test("A group whose primary now belongs to another group falls back to its remaining card")
    func primaryInAnotherGroupHandsTheFaceOver() {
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

    @Test("A group with no active card has no face")
    func groupWithNoActiveCardHasNoFace() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 1, archived: true)
        let alone = Self.card("Alone", lastInteractedDaysAgo: 5)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, alone])

        #expect(grouping.cards(of: mom.id).isEmpty)
        #expect(grouping.anchor(of: alone) == Self.base.addingTimeInterval(-5 * Self.day))
    }

    @Test("An archived member is not in the family, and its interaction counts toward the anchor")
    func archivedMemberIsNotFamilyButCountsTowardTheAnchor() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 20)
        let old = Self.card("Mom old", group: groupId, lastInteractedDaysAgo: 1, archived: true)
        let older = Self.card("Mom older", group: groupId, lastInteractedDaysAgo: 30, archived: true)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, old, older])

        #expect(grouping.family(of: mom.id) == [mom.id])
        #expect(!grouping.isAbsorbed(old.id))
        #expect(grouping.anchor(of: mom) == Self.base.addingTimeInterval(-1 * Self.day))
    }

    /// Contact Detail reads `latestInteraction(of:)` for its overdue and "last talked" lines, so it must see
    /// the archived member the anchor sees.
    @Test("latestInteraction counts an archived member, and the anchor agrees")
    func latestInteractionCountsAnArchivedMember() {
        let groupId = UUID()
        let mom = Self.card("Mom", group: groupId, lastInteractedDaysAgo: 30)
        let old = Self.card("Mom old", group: groupId, lastInteractedDaysAgo: 1, archived: true)
        let lone = Self.card("Luke", lastInteractedDaysAgo: nil, createdDaysAgo: 10)
        let grouping = ContactGrouping(groups: [Self.group(groupId, primary: mom)], cards: [mom, old, lone])

        #expect(grouping.latestInteraction(of: mom) == Self.base.addingTimeInterval(-1 * Self.day))
        #expect(grouping.anchor(of: mom) == grouping.latestInteraction(of: mom))
        #expect(grouping.latestInteraction(of: lone) == nil)
        #expect(grouping.anchor(of: lone) == lone.createdAt)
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
