import Foundation
import Observation
import SwiftUI

public struct DuplicateCandidateState: Sendable, Identifiable, Equatable {
    public struct Member: Sendable, Equatable {
        public let contactId: UUID
        public let displayName: String
        public let phone: String?
        public let email: String?
        /// The card's own cadence ("Every 2 weeks"), or "Not tracked".
        public let cadenceText: String
    }

    /// The 2 local contact ids, sorted and joined by "|". Skip stores it
    /// (ARCHITECTURE.md §10 item 6).
    public var id: String { MergeDuplicatesViewModel.pairKey(a.contactId, b.contactId) }
    public let a: Member
    public let b: Member
    public let confidence: DuplicateCandidate.Confidence
    public let rationale: String
    public var primaryIsA: Bool
    /// True for a pair the user picked on the Link two contacts sheet.
    public let isPicked: Bool
    /// The face of a group one card is in, when neither card is that face
    /// and the user hasn't picked a primary. Merge keeps it as the group's
    /// primary, and the card says so. Picking a tile clears it.
    public var keptFace: Member?
}

/// One virtual group on the Merged section: 2 or more active cards.
public struct MergedGroupState: Sendable, Identifiable, Equatable {
    public let id: UUID
    /// The primary first, then by name.
    public let names: [String]
}

/// Merge Duplicates (ARCHITECTURE.md §10 item 6, TF-10). Merge and unmerge go
/// through `SchedulingPass.regroup`, so the group write, the cycle carry and
/// the reschedule share one lock span. Skip stores the pair key and runs no
/// pass. Each write checks the entitlement first: while locked it opens the
/// paywall and writes nothing.
///
/// `@MainActor`: every caller is a view, and the screen reads this state on
/// the main actor.
@Observable @MainActor
public final class MergeDuplicatesViewModel {

    public private(set) var candidates: [DuplicateCandidateState] = []
    public private(set) var merged: [MergedGroupState] = []
    private(set) var loadState: RegardsLoadState = .loading
    /// True while a merge, unmerge or skip is writing. The buttons are off.
    private(set) var isSaving = false
    /// A failed write's message, shown in an alert with OK.
    var alertMessage: String?
    var isLinkSheetPresented = false
    /// Every active card, sorted by name, for the link sheet.
    private(set) var activeContacts: [Contact] = []

    private let contacts: any ContactRepository
    private let groups: any ContactGroupRepository
    private let scheduler: SchedulingPass
    /// Nil when the launch has no billing, which never locks (TF-14).
    private let entitlement: EntitlementStore?
    private let clock: () -> Date
    /// Speaks the link result. Injected so a test can see what was said.
    private let announce: @MainActor (String) -> Void
    /// The link result, held until the sheet is gone. Dismissing the sheet
    /// moves VoiceOver focus, and a focus change flushes speech (see
    /// `RowActionAnnouncer`), so an announcement posted before it is lost.
    @ObservationIgnored private var pendingLinkAnnouncement: String?
    private let detector = DuplicateDetector()
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var cardsById: [UUID: Contact] = [:]
    @ObservationIgnored private var groupsById: [UUID: ContactGroup] = [:]
    /// Faces as the pass sees them, so the default primary and the Merged
    /// rows name the card that gets the group's reminders.
    @ObservationIgnored private var grouping = ContactGrouping(groups: [], cards: [])
    /// Picked pair keys, newest first.
    @ObservationIgnored private var pickedKeys: [String] = []

    /// Internal, not public: `EntitlementStore` is internal.
    init(
        contacts: any ContactRepository,
        groups: any ContactGroupRepository,
        scheduler: SchedulingPass,
        entitlement: EntitlementStore? = nil,
        clock: @escaping () -> Date = { Date() },
        announce: @escaping @MainActor (String) -> Void = { RowActionAccessibilityEffects.live.announce($0) }
    ) {
        self.contacts = contacts
        self.groups = groups
        self.scheduler = scheduler
        self.entitlement = entitlement
        self.clock = clock
        self.announce = announce
    }

    /// True while the trial has ended (TF-14). Labels and hints read it.
    var isLocked: Bool { entitlement?.isLocked ?? false }

    /// The write gate. False while locked, and then the paywall opens.
    func allowsChange() -> Bool { entitlement?.allowsChange() ?? true }

    // MARK: - Loading

    /// Loads once. A failed load can be retried.
    public func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        loadState = .loading
        if await !reload() { hasLoaded = false }
    }

    /// Reads cards, groups and skipped pairs, and rebuilds both sections.
    /// Each remaining candidate keeps its primary choice.
    @discardableResult
    private func reload() async -> Bool {
        let all: [Contact]
        let allGroups: [ContactGroup]
        let dismissed: Set<String>
        do {
            all = try await contacts.fetchAll()
            allGroups = try await groups.fetchAll()
            dismissed = try await groups.dismissedPairKeys()
        } catch {
            Self.log.error("failed to read contacts for duplicate detection: \(error, privacy: .private)")
            candidates = []
            merged = []
            loadState = .failed
            return false
        }
        let active = all.filter(\.isActive)
        cardsById = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { kept, _ in kept })
        groupsById = Dictionary(allGroups.map { ($0.id, $0) }, uniquingKeysWith: { kept, _ in kept })
        grouping = ContactGrouping(groups: allGroups, cards: active)
        activeContacts = active.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        merged = Self.mergedGroups(groups: allGroups, cards: active)

        let previous = primaryChoices()
        var built: [DuplicateCandidateState] = []
        for key in pickedKeys {
            guard let old = candidates.first(where: { $0.id == key }),
                  let state = candidate(old.a.contactId, old.b.contactId, match: nil, previous: previous)
            else { continue }
            built.append(state)
        }
        pickedKeys = built.map(\.id)
        let inputs = active.map { contact in
            DuplicateDetector.Input(
                contactId: contact.id,
                displayName: contact.displayName,
                phones: Self.handles(contact.phoneNumbers, plus: contact.preferredChannelValue, isEmail: false),
                emails: Self.handles(contact.emailAddresses, plus: contact.preferredChannelValue, isEmail: true)
            )
        }
        for pair in detector.candidates(from: inputs) {
            let key = Self.pairKey(pair.contactA, pair.contactB)
            guard !dismissed.contains(key), !built.contains(where: { $0.id == key }),
                  let state = candidate(pair.contactA, pair.contactB, match: pair, previous: previous)
            else { continue }
            built.append(state)
        }
        candidates = built
        loadState = .loaded
        return true
    }

    /// The primary of each candidate, except one that still keeps a face: it
    /// has no choice to carry over, so a reload works its face out again.
    private func primaryChoices() -> [String: Bool] {
        Dictionary(
            candidates.filter { $0.keptFace == nil }.map { ($0.id, $0.primaryIsA) },
            uniquingKeysWith: { kept, _ in kept }
        )
    }

    /// Nil unless both cards are active and not in the same group already.
    /// `match` is the detector's pair, or nil for a pair the user picked.
    private func candidate(
        _ first: UUID, _ second: UUID,
        match: DuplicateCandidate?,
        previous: [String: Bool]
    ) -> DuplicateCandidateState? {
        let (aId, bId) = first.uuidString < second.uuidString ? (first, second) : (second, first)
        guard aId != bId, let cardA = cardsById[aId], let cardB = cardsById[bId],
              cardA.contactGroupId == nil || cardA.contactGroupId != cardB.contactGroupId else { return nil }
        let choice = previous[Self.pairKey(aId, bId)]
        return DuplicateCandidateState(
            a: Self.member(from: cardA),
            b: Self.member(from: cardB),
            confidence: match?.confidence ?? .low,
            rationale: match?.rationale ?? Self.pickedRationale,
            primaryIsA: choice ?? defaultPrimaryIsA(cardA, cardB),
            isPicked: match == nil,
            keptFace: choice == nil ? keptFace(cardA, cardB).map(Self.member(from:)) : nil
        )
    }

    /// The face of A's group, else B's, when neither card is a face. Merging
    /// joins that group, and its face stays primary unless the user picks.
    private func keptFace(_ cardA: Contact, _ cardB: Contact) -> Contact? {
        let faces = [cardA, cardB].filter { $0.contactGroupId != nil }.map { grouping.faceId(of: $0.id) }
        guard !faces.contains(cardA.id), !faces.contains(cardB.id), let face = faces.first else { return nil }
        return cardsById[face]
    }

    /// The card that is already a group's face, else a tracked card, else A.
    private func defaultPrimaryIsA(_ cardA: Contact, _ cardB: Contact) -> Bool {
        func isFace(_ card: Contact) -> Bool {
            card.contactGroupId != nil && grouping.faceId(of: card.id) == card.id
        }
        if isFace(cardA) { return true }
        if isFace(cardB) { return false }
        return cardA.tracked || !cardB.tracked
    }

    // MARK: - Choices

    public func setPrimary(for id: String, isA: Bool) {
        guard let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        candidates[idx].primaryIsA = isA
        candidates[idx].keptFace = nil
    }

    /// Opens the link sheet, or the paywall while locked.
    func openLinkSheet() {
        guard allowsChange() else { return }
        isLinkSheetPresented = true
    }

    /// The cards the link sheet offers, matching `searchText`. Once a first
    /// card is picked, the other cards of its group are hidden: they are
    /// merged with it already.
    func linkChoices(firstPick: UUID?, searchText: String) -> [Contact] {
        let groupId = firstPick.flatMap { cardsById[$0]?.contactGroupId }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return activeContacts.filter { card in
            if let groupId, card.id != firstPick, card.contactGroupId == groupId { return false }
            return query.isEmpty || card.displayName.localizedStandardContains(query)
        }
    }

    /// Puts the 2 picked cards at the top of Suggestions, for the user to
    /// confirm with Merge. Writes nothing. A pair that is a suggestion
    /// already moves to the top. Either way VoiceOver hears where it went,
    /// once the sheet is gone (`announcePendingLink`). A refused pair (a
    /// card went away, or both are in one group) says so.
    func addPickedPair(_ first: UUID, _ second: UUID) {
        guard let state = candidate(first, second, match: nil, previous: primaryChoices()) else {
            pendingLinkAnnouncement = Self.linkRefusedAnnouncement
            return
        }
        pickedKeys.removeAll { $0 == state.id }
        pickedKeys.insert(state.id, at: 0)
        candidates.removeAll { $0.id == state.id }
        candidates.insert(state, at: 0)
        pendingLinkAnnouncement = Self.linkedAnnouncement(state)
    }

    /// Speaks the held link result once. The screen calls it after the
    /// link sheet is dismissed and the run loop has settled. Cancel holds
    /// nothing, so it speaks nothing.
    func announcePendingLink() {
        guard let message = pendingLinkAnnouncement else { return }
        pendingLinkAnnouncement = nil
        announce(message)
    }

    nonisolated static let linkRefusedAnnouncement = "Couldn't link these 2 cards. They may be merged already."

    nonisolated static func linkedAnnouncement(_ state: DuplicateCandidateState) -> String {
        "Linked \(namesText([state.a.displayName, state.b.displayName])). They're at the top of Suggestions."
    }

    // MARK: - Writes

    /// Merges the candidate's 2 cards, and every active card already in
    /// either card's group, under the chosen primary, or the kept face when
    /// the user picked none. Reuses the primary's group id, else the other
    /// card's, else a new one. False when locked, busy, or the group write
    /// failed (then the alert shows).
    @discardableResult
    func merge(candidateId: String) async -> Bool {
        guard !isSaving, let candidate = candidates.first(where: { $0.id == candidateId }) else { return false }
        guard allowsChange() else { return false }
        let (pickedId, otherId) = candidate.primaryIsA
            ? (candidate.a.contactId, candidate.b.contactId)
            : (candidate.b.contactId, candidate.a.contactId)
        let primaryId = candidate.keptFace?.contactId ?? pickedId
        guard let primary = cardsById[primaryId], let picked = cardsById[pickedId],
              let other = cardsById[otherId] else { return false }
        let groupIds = Set([picked.contactGroupId, other.contactGroupId].compactMap { $0 })
        let memberIds = [primaryId] + activeContacts
            .filter { card in
                card.id != primaryId
                    && (card.id == pickedId || card.id == otherId || card.contactGroupId.map(groupIds.contains) == true)
            }
            .map(\.id)
        let existing = (primary.contactGroupId ?? other.contactGroupId).flatMap { groupsById[$0] }
        let group = ContactGroup(
            id: primary.contactGroupId ?? other.contactGroupId ?? UUID(),
            displayName: primary.displayName,
            primaryContactId: primaryId,
            createdAt: existing?.createdAt ?? clock(),
            createdBy: existing?.createdBy ?? (candidate.isPicked ? .user : .suggestionAccepted)
        )
        let groups = self.groups
        let names = Self.namesText([candidate.a.displayName, candidate.b.displayName])
        return await regroup(failure: "Couldn't merge \(names). Try again.") {
            try await groups.merge(group, memberIds: memberIds)
        }
    }

    /// Deletes the group, so each card stands alone again. The pair comes
    /// back as a suggestion when the detector still matches it.
    @discardableResult
    func unmerge(groupId: UUID) async -> Bool {
        guard !isSaving, let group = merged.first(where: { $0.id == groupId }) else { return false }
        guard allowsChange() else { return false }
        let groups = self.groups
        return await regroup(failure: "Couldn't unmerge \(Self.namesText(group.names)). Try again.") {
            try await groups.delete(id: groupId)
        }
    }

    /// Stores the pair key so the suggestion never comes back. Runs no pass:
    /// nothing is scheduled differently.
    @discardableResult
    func skip(candidateId: String) async -> Bool {
        guard !isSaving, candidates.contains(where: { $0.id == candidateId }) else { return false }
        guard allowsChange() else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try await groups.dismissPair(candidateId, at: clock())
        } catch {
            Self.log.error("skip failed: \(String(describing: type(of: error)), privacy: .public)")
            alertMessage = "Couldn't skip this suggestion. Try again."
            return false
        }
        pickedKeys.removeAll { $0 == candidateId }
        candidates.removeAll { $0.id == candidateId }
        return true
    }

    /// Runs `change` through `scheduler.regroup`. A failed group write shows
    /// `failure` and reloads, so a pair whose card went away since the load
    /// (a reconcile archived it) leaves the list instead of failing again on
    /// every retry. A failure after the write landed (the carry or the
    /// reschedule) is logged only: the merge stands, and the next foreground
    /// `runFull()` repairs the rows (the starter-save precedent).
    private func regroup(failure: String, _ change: @escaping @Sendable () async throws -> Void) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        let mark = WriteMark()
        do {
            try await scheduler.regroup {
                try await change()
                await mark.set()
            }
        } catch {
            // The type only, as `.public`: an error can carry contact values.
            let errorType = String(describing: type(of: error))
            guard await mark.landed else {
                Self.log.error("group write failed: \(errorType, privacy: .public)")
                alertMessage = failure
                if await !reload() { hasLoaded = false }
                return false
            }
            Self.log.error("reschedule after a group write failed: \(errorType, privacy: .public)")
        }
        // The write stands. A failed read shows the load error, and Try Again
        // has to read again, so `load()` must not take this for a done load.
        if await !reload() { hasLoaded = false }
        return true
    }

    // MARK: - Helpers

    static let log = RegardsLogger.feature("MergeDuplicates")
    nonisolated static let pickedRationale = "picked by you"

    /// The 2 ids, sorted and joined by "|".
    nonisolated static func pairKey(_ first: UUID, _ second: UUID) -> String {
        let (a, b) = first.uuidString < second.uuidString ? (first, second) : (second, first)
        return "\(a.uuidString)|\(b.uuidString)"
    }

    /// "A and B", or "A, B and C".
    nonisolated static func namesText(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// Every handle of one kind, plus the preferred value when it is that
    /// kind, so a card whose handle lists are empty still matches.
    nonisolated static func handles(_ values: [String], plus preferred: String, isEmail: Bool) -> [String] {
        let isKind = isEmail
            ? ChannelCatalog.isEmail(preferred)
            : !preferred.isEmpty && ChannelCatalog.isPhoneE164(ChannelCatalog.normalizedPhone(preferred))
        return isKind && !values.contains(preferred) ? values + [preferred] : values
    }

    /// Groups with 2 or more active cards, the face first (`ContactGrouping`:
    /// the primary, or the fallback face when the primary was archived),
    /// ordered by the first name.
    nonisolated static func mergedGroups(groups: [ContactGroup], cards: [Contact]) -> [MergedGroupState] {
        let grouping = ContactGrouping(groups: groups, cards: cards)
        let byGroup = Dictionary(grouping: cards.filter { $0.contactGroupId != nil }, by: { $0.contactGroupId })
        return groups.compactMap { group -> MergedGroupState? in
            guard let members = byGroup[group.id], members.count >= 2 else { return nil }
            let face = grouping.faceId(of: members[0].id)
            let sorted = members.sorted { lhs, rhs in
                if (lhs.id == face) != (rhs.id == face) { return lhs.id == face }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
            return MergedGroupState(id: group.id, names: sorted.map(\.displayName))
        }
        .sorted { ($0.names.first ?? "", $0.id.uuidString) < ($1.names.first ?? "", $1.id.uuidString) }
    }

    nonisolated static func member(from contact: Contact) -> DuplicateCandidateState.Member {
        var phone: String?
        var email: String?
        let value = contact.preferredChannelValue
        if !value.isEmpty {
            if ChannelCatalog.isEmail(value) { email = value } else { phone = value }
        }
        let cadence = CadenceDescriptor.describe(days: contact.cadenceDays ?? 0)
        return DuplicateCandidateState.Member(
            contactId: contact.id,
            displayName: contact.displayName,
            phone: phone,
            email: email,
            cadenceText: contact.isCadenceEligible
                ? cadence.prefix(1).uppercased() + cadence.dropFirst()
                : "Not tracked"
        )
    }
}

/// Set by the `regroup` closure once the group write returns, so a failure
/// after it (the carry or the reschedule) is told apart from a failed write.
private actor WriteMark {
    private(set) var landed = false
    func set() { landed = true }
}
