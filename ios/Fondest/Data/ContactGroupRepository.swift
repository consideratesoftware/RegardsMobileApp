import Foundation

/// Virtual-merge groups (ARCHITECTURE.md §7 `ContactGroup`) and the duplicate
/// suggestions the user skipped. Split out of `Repositories.swift` at the
/// lint length limit. A group write never touches system Contacts.
public protocol ContactGroupRepository: Sendable {
    func fetchAll() async throws -> [ContactGroup]
    func fetch(id: UUID) async throws -> ContactGroup?
    func upsert(_ group: ContactGroup) async throws
    /// Deletes the virtual group and clears `contactGroupId` on every member.
    func delete(id: UUID) async throws
    /// Stores `group` and sets `contactGroupId` to `group.id` on each card in
    /// `memberIds`, in one transaction (TF-10). A card in another group moves
    /// to this one. Every other Contact column stays as it is, so a merge
    /// never moves `lastInteractedAt` (§9a). Cards already in the group and
    /// not listed stay in it.
    ///
    /// Throws `ContactGroupWriteError.memberUnavailable` and writes nothing
    /// when an id is missing or archived, when fewer than 2 distinct ids are
    /// given, or when `group.primaryContactId` is not in `memberIds`.
    func merge(_ group: ContactGroup, memberIds: [UUID]) async throws
    /// The keys of every skipped duplicate suggestion: the 2 local contact
    /// ids, sorted and joined by "|".
    func dismissedPairKeys() async throws -> Set<String>
    /// Stores a skipped suggestion's key. Skipping a key again keeps the
    /// first date and doesn't throw.
    func dismissPair(_ pairKey: String, at date: Date) async throws
}

/// The input rule `ContactGroupRepository.merge` enforces on every backend,
/// checked before anything is written.
public enum ContactGroupWriteError: Error, Equatable {
    /// A listed card is missing or archived, fewer than 2 cards were given,
    /// or the primary isn't one of them.
    case memberUnavailable
}
