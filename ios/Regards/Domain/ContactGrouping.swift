import Foundation

/// Answers every virtual-merge question (ARCHITECTURE.md §7 "Scheduling
/// under virtual merges") from one set of inputs, so every reader of a
/// `ScheduleSnapshot` agrees on who a group's face is and what its anchor is.
///
/// - A group has a face when its `primaryContactId` is an active card whose
///   `contactGroupId` is that group. A group with no face (its primary was
///   archived or moved to another group) has no effect: each card stands
///   alone.
/// - A card in a group with a face, other than the face, is absorbed.
/// - The face's anchor is the latest `lastInteractedAt` across its family,
///   else the face's `createdAt`. Everyone else keeps
///   `lastInteractedAt ?? createdAt` (§9 contract 3).
///
/// Archived cards count for nothing; the inputs should hold active cards
/// only, and an archived one is ignored.
public struct ContactGrouping: Sendable, Equatable {
    /// Active cards by id.
    private let cardsById: [UUID: Contact]
    /// Group id to its face's id, for groups that have a face.
    private let faceByGroup: [UUID: UUID]
    /// Group id to its active members, for groups that have a face.
    private let membersByGroup: [UUID: [Contact]]

    /// `cards` may repeat a card (a tracked grouped card is in both of a
    /// snapshot's lists); the first copy wins.
    public init(groups: [ContactGroup], cards: [Contact]) {
        var byId: [UUID: Contact] = [:]
        for card in cards where card.isActive && byId[card.id] == nil {
            byId[card.id] = card
        }
        var faces: [UUID: UUID] = [:]
        for group in groups {
            guard let primary = byId[group.primaryContactId],
                  primary.contactGroupId == group.id else { continue }
            faces[group.id] = primary.id
        }
        var members: [UUID: [Contact]] = [:]
        for card in byId.values {
            guard let groupId = card.contactGroupId, faces[groupId] != nil else { continue }
            members[groupId, default: []].append(card)
        }
        self.cardsById = byId
        self.faceByGroup = faces
        self.membersByGroup = members
    }

    /// The face of the card's group when that group has a face, else the
    /// card itself.
    public func faceId(of contactId: UUID) -> UUID {
        guard let groupId = cardsById[contactId]?.contactGroupId,
              let face = faceByGroup[groupId] else { return contactId }
        return face
    }

    /// True for a grouped card that is not its group's face. It gets no
    /// cadence row and no list row of its own.
    public func isAbsorbed(_ contactId: UUID) -> Bool {
        faceId(of: contactId) != contactId
    }

    /// The ids of `cards(of:)`, or just the card when it is ungrouped, in a
    /// group with no face, or unknown.
    public func family(of contactId: UUID) -> [UUID] {
        let family = cards(of: contactId).map(\.id)
        return family.isEmpty ? [contactId] : family
    }

    /// The card's family as cards: the face first, then by display name, then
    /// by id. Just the card when it stands alone; empty for an unknown id.
    public func cards(of contactId: UUID) -> [Contact] {
        guard let card = cardsById[contactId] else { return [] }
        guard let groupId = card.contactGroupId,
              let face = faceByGroup[groupId],
              let members = membersByGroup[groupId] else { return [card] }
        return members.sorted { lhs, rhs in
            if (lhs.id == face) != (rhs.id == face) { return lhs.id == face }
            if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// The date the card's next cadence cycle counts from. For a face, the
    /// latest `lastInteractedAt` across its family (with `contact`'s own
    /// value in place of its stored copy), else the face's `createdAt`. For
    /// any other card, `lastInteractedAt ?? createdAt`.
    public func anchor(of contact: Contact) -> Date {
        guard let groupId = contact.contactGroupId,
              faceByGroup[groupId] == contact.id,
              let members = membersByGroup[groupId] else {
            return contact.lastInteractedAt ?? contact.createdAt
        }
        var dates = members.filter { $0.id != contact.id }.compactMap(\.lastInteractedAt)
        if let own = contact.lastInteractedAt { dates.append(own) }
        return dates.max() ?? contact.createdAt
    }
}
