import Foundation

// `MockStore`'s group writes and skipped suggestions, split out of
// `MockRepositories.swift` at the lint length limit. Each mirrors
// `GRDBContactGroupRepository`.

extension MockStore {
    func allGroups() -> [ContactGroup] { Array(groups.values) }
    func group(id: UUID) -> ContactGroup? { groups[id] }

    /// The snapshot carries groups (TF-10), and GRDB's schedule observation
    /// re-reads after a ContactGroup write, so this broadcasts too.
    func upsertGroup(_ g: ContactGroup) throws {
        groups[g.id] = try mockStoredGroup(g)
        broadcastScheduleChange()
    }

    func deleteGroup(id: UUID) {
        groups.removeValue(forKey: id)
        contacts = contacts.mapValues { contact in
            var updated = contact
            if updated.contactGroupId == id { updated.contactGroupId = nil }
            return updated
        }
        // GRDB's real FK `ON DELETE SET NULL` writes every member row, and `observeTracked()`'s region-based
        // observation fires on any write to the Contact table regardless of whether the *filtered* result changed —
        // so a subscriber sees a fresh (if content-identical) emission after a group delete there. Without this call
        // the mock silently drifted from that: a group delete never broadcast here, so a subscriber-driven parity
        // test comparing the two backends would see GRDB emit and the mock stay silent.
        broadcastTrackedChange()
        broadcastScheduleChange()
    }

    /// Checks every rule before writing, and the actor runs it in one step,
    /// so a refused merge writes nothing, as GRDB's rolled-back transaction.
    /// Moves only `contactGroupId`. Broadcasts for the same R23 parity as
    /// `deleteGroup`.
    func merge(_ group: ContactGroup, memberIds: [UUID]) throws {
        let ids = Set(memberIds)
        guard ids.count >= 2, ids.contains(group.primaryContactId),
              ids.allSatisfy({ contacts[$0]?.isActive == true }) else {
            throw ContactGroupWriteError.memberUnavailable
        }
        groups[group.id] = try mockStoredGroup(group)
        for id in ids {
            contacts[id]?.contactGroupId = group.id
        }
        broadcastTrackedChange()
        broadcastScheduleChange()
    }

    func dismissedPairKeys() -> Set<String> { Set(dismissedPairs.keys) }

    /// Keeps the first date, as GRDB's `INSERT OR IGNORE`. No broadcast: the
    /// snapshot doesn't carry dismissals.
    func dismissPair(_ pairKey: String, at date: Date) {
        if dismissedPairs[pairKey] == nil {
            dismissedPairs[pairKey] = mockStoredDate(date)
        }
    }
}
