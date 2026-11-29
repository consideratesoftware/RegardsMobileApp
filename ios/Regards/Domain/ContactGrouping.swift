import Foundation

/// Answers every virtual-merge question (ARCHITECTURE.md §7 "Scheduling
/// under virtual merges") from one set of inputs, so every reader of a
/// `ScheduleSnapshot` agrees on who a group's face is and what its anchor is.
///
/// - A group's face is its `primaryContactId` when that is an active card
///   whose `contactGroupId` is that group. When it isn't (the primary was
///   archived or moved to another group), the face is the group's
///   earliest-created tracked active card, else its earliest-created active
///   card, ties by id, so the group stays one target. A group with no active card has no face.
/// - A card in a group with a face, other than the face, is absorbed.
/// - The face's anchor is the latest `lastInteractedAt` across every card
///   of the group, archived ones too, else the face's `createdAt`. An
///   archived card's interactions still happened, so archiving one never
///   moves the group's cycle earlier. Everyone else keeps
///   `lastInteractedAt ?? createdAt` (§9 contract 3).
///
/// An archived card is never a face, a family member or absorbed; it counts
/// only toward its group's anchor.
public struct ContactGrouping: Sendable, Equatable {
    /// Active cards by id.
    private let cardsById: [UUID: Contact]
    /// Group id to its face's id, for groups that have a face.
    private let faceByGroup: [UUID: UUID]
    /// Group id to its active members, for groups that have a face.
    private let membersByGroup: [UUID: [Contact]]
    /// Group id to the latest `lastInteractedAt` of its archived cards.
    private let archivedLastByGroup: [UUID: Date]

    /// `cards` may repeat a card (a tracked grouped card is in both of a
    /// snapshot's lists); the first copy wins.
    public init(groups: [ContactGroup], cards: [Contact]) {
        var byId: [UUID: Contact] = [:]
        var archivedLast: [UUID: Date] = [:]
        for card in cards {
            guard card.isActive else {
                if let groupId = card.contactGroupId, let last = card.lastInteractedAt {
                    archivedLast[groupId] = max(archivedLast[groupId] ?? last, last)
                }
                continue
            }
            if byId[card.id] == nil { byId[card.id] = card }
        }
        var active: [UUID: [Contact]] = [:]
        for card in byId.values {
            guard let groupId = card.contactGroupId else { continue }
            active[groupId, default: []].append(card)
        }
        var faces: [UUID: UUID] = [:]
        var members: [UUID: [Contact]] = [:]
        for group in groups {
            guard let cards = active[group.id], !cards.isEmpty else { continue }
            if let primary = byId[group.primaryContactId], primary.contactGroupId == group.id {
                faces[group.id] = primary.id
            } else if let fallback = cards.min(by: { lhs, rhs in
                // A tracked card first: the face's tracking is the group's,
                // and an untracked face would silence a tracked member.
                if lhs.tracked != rhs.tracked { return lhs.tracked }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }) {
                faces[group.id] = fallback.id
            }
            members[group.id] = cards
        }
        self.cardsById = byId
        self.faceByGroup = faces
        self.membersByGroup = members
        self.archivedLastByGroup = archivedLast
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

    /// The date the card's next cadence cycle counts from:
    /// `latestInteraction(of:) ?? createdAt`.
    public func anchor(of contact: Contact) -> Date {
        latestInteraction(of: contact) ?? contact.createdAt
    }

    /// For a face, the latest `lastInteractedAt` across its family and the
    /// group's archived cards (with `contact`'s own value in place of its
    /// stored copy), or nil when none has one. For any other card, its own
    /// `lastInteractedAt`. Contact Detail's "last talked" line reads this, so
    /// it agrees with the anchor.
    public func latestInteraction(of contact: Contact) -> Date? {
        guard let groupId = contact.contactGroupId,
              faceByGroup[groupId] == contact.id,
              let members = membersByGroup[groupId] else {
            return contact.lastInteractedAt
        }
        var dates = members.filter { $0.id != contact.id }.compactMap(\.lastInteractedAt)
        if let own = contact.lastInteractedAt { dates.append(own) }
        if let archived = archivedLastByGroup[groupId] { dates.append(archived) }
        return dates.max()
    }
}
