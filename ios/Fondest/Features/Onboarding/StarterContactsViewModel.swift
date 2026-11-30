import Foundation
import Observation
import SwiftUI

/// State behind the starter-contacts picker (TF-11, §14 PR29): choose up to 3
/// imported contacts to keep in touch with, and how often. The same screen
/// serves first-run onboarding and the Settings row "Choose people to keep in
/// touch with".
///
/// **What is offered.** Every active imported contact, sorted by name. On a
/// fresh install under limited Contacts access, only the shared contacts were
/// imported, so only they show. After a downgrade from full access, contacts
/// imported earlier stay active (§7: a limited read never archives) and show
/// here too, as in All Contacts. Archived contacts are never offered. In
/// Settings, a card merged into another card's group is not offered either
/// (TF-10): the group follows its primary's tracking, so a toggle on that
/// card would have no effect.
///
/// **What Save writes.** Only the difference from what was tracked when the
/// list loaded, one `updateTracking` call per changed contact: a picked
/// contact gets its cadence, a contact that was tracked and is no longer
/// picked gets `nil` (untracked). `updateTracking` moves `tracked` and
/// `cadenceDays` and nothing else, so a foreground reconcile landing during
/// the save can't be reverted. `lastInteractedAt` stays unchanged, so a
/// contact never interacted with keeps `createdAt` as the anchor (decision
/// #29). Skip writes nothing. A locked Save (TF-14) opens the paywall and
/// writes nothing; onboarding passes no store, so setup is never gated.
///
/// **The cap.** 3 picks. A 4th is refused with an inline message and an
/// announcement. Contacts that were already tracked before this screen opened
/// start picked even if there are more than 3, so opening and saving never
/// untracks anyone by surprise; the cap only stops adding.
@Observable @MainActor
final class StarterContactsViewModel {
    struct CadenceChoice: Equatable, Hashable, Sendable, Identifiable {
        let days: Int
        let title: String
        var id: Int { days }
    }

    static let maxSelection = 3
    static let defaultCadenceDays = 14
    static let cadencePresets = [
        CadenceChoice(days: 7, title: "Weekly"),
        CadenceChoice(days: 14, title: "Every 2 weeks"),
        CadenceChoice(days: 30, title: "Monthly"),
        CadenceChoice(days: 90, title: "Quarterly")
    ]

    static let limitMessage = "You can pick up to 3 people. Remove one to choose someone else."
    static let saveFailedMessage = "Couldn't save your picks. Try again."

    private(set) var loadState: RegardsLoadState = .loading
    /// Every offered contact, sorted by name.
    private(set) var contacts: [Contact] = []
    /// Picked contact ids with the cadence chosen for each.
    private(set) var selection: [UUID: Int] = [:]
    private(set) var isSaving = false
    /// Counts saves that started with something to write, so the screen can
    /// say "Saving" once per save while Done waits on the writes and the
    /// reschedule (PR #67's `reschedulesStarted` precedent).
    private(set) var savesStarted = 0
    /// Set once Done or Skip has finished the screen, so nothing can change
    /// or write after the caller starts leaving (onboarding completes, or
    /// Settings pops). A partial save that leaves unsaved changes doesn't set
    /// it: the screen stays and Done offers what is left.
    private(set) var isFinished = false
    /// The one inline message slot: a refused 4th pick, a save problem, or
    /// the result of a save that dropped archived picks. Cleared by the next
    /// pick, cadence change, or save attempt.
    private(set) var statusMessage: String?
    /// Whether `statusMessage` reports a problem (a refused pick, a failed
    /// save) rather than a result (a save that dropped archived picks), so
    /// the screen styles it as one.
    private(set) var statusIsProblem = false

    private let repository: any ContactRepository
    /// Nil in onboarding, which runs before any group can exist.
    private let groups: (any ContactGroupRepository)?
    private let entitlement: EntitlementStore?
    private let onSaved: @MainActor ([UUID]) async -> Void
    private let announce: @MainActor (String) -> Void
    /// What was tracked when the list last loaded or saved. Save writes the
    /// difference between this and `selection`.
    @ObservationIgnored private var baseline: [UUID: Int] = [:]
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var loadGeneration = 0
    private static let log = RegardsLogger.feature("StarterContacts")

    /// `onSaved` is deliberately undefaulted, like `ReminderWindowsViewModel`'s:
    /// it is how a tracking write reaches SchedulingPass (§9: starter tracking
    /// is a cadence edit), and a defaulted no-op is how a picker ends up
    /// tracking contacts nothing schedules. A `save()` that lands at least 1
    /// write calls it exactly once, before returning, with exactly the ids
    /// whose `updateTracking` returned true in that call, including when a
    /// later write throws. Skip and a save with nothing to write never call
    /// it. `isSaving` stays true while it runs, so Done reads "Saving…" and the
    /// screen can't finish before it returns. `entitlement` nil gives no lock.
    init(
        contacts: any ContactRepository,
        groups: (any ContactGroupRepository)? = nil,
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
        entitlement: EntitlementStore? = nil,
        onSaved: @escaping @MainActor ([UUID]) async -> Void
    ) {
        self.repository = contacts
        self.groups = groups
        self.announce = announce
        self.entitlement = entitlement
        self.onSaved = onSaved
    }

    // MARK: - Reading

    /// Offered contacts matching the search text, ignoring case and accents
    /// ("jose" finds "José"). An empty or blank query shows everyone. The
    /// screen owns the text, as `AllContactsScreen` does.
    func filtered(searchText: String) -> [Contact] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return contacts }
        return contacts.filter { $0.displayName.localizedStandardContains(query) }
    }

    /// "0 of 3 picked", "2 of 3 picked". Past 3 (more contacts were already
    /// tracked than the cap allows) it drops the "of 3", which would be wrong.
    var countSummary: String {
        if selection.count > Self.maxSelection { return "\(selection.count) picked" }
        return "\(selection.count) of \(Self.maxSelection) picked"
    }

    func isSelected(_ id: UUID) -> Bool { selection[id] != nil }

    func cadenceDays(for id: UUID) -> Int? { selection[id] }

    /// The 4 presets, plus the contact's current cadence when it is something
    /// else (a custom value tracked earlier), so the menu never shows a value
    /// it can't list.
    func cadenceChoices(for id: UUID) -> [CadenceChoice] {
        guard let days = selection[id], !Self.cadencePresets.contains(where: { $0.days == days }) else {
            return Self.cadencePresets
        }
        let description = CadenceDescriptor.describe(days: days)
        let title = description.prefix(1).uppercased() + description.dropFirst()
        return Self.cadencePresets + [CadenceChoice(days: days, title: title)]
    }

    /// Whether Done has something to write. Picking nobody on a fresh install
    /// has nothing to save, so onboarding's Skip is the way out.
    var canSave: Bool {
        loadState == .loaded && !isSaving && !isFinished && hasUnsavedChanges
    }

    private var hasUnsavedChanges: Bool { selection != baseline }

    // MARK: - Load

    /// Reads the offered contacts. The first successful load also picks the
    /// contacts that are already tracked; a later load (a retry, or the
    /// refresh after a failed save) keeps the user's picks, minus anyone no
    /// longer offered.
    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        if loadState != .loaded { loadState = .loading }
        guard let snapshot = await readSnapshot() else {
            guard generation == loadGeneration else { return }
            contacts = []
            loadState = .failed
            return
        }
        guard generation == loadGeneration else { return }
        apply(snapshot)
        loadState = .loaded
    }

    // MARK: - Picking

    /// Picks or unpicks a contact. Returns `false` when a 4th pick is refused,
    /// and when the toggle is ignored: the list isn't loaded, a save is
    /// writing, the screen is finished, or the contact isn't offered. A newly
    /// picked contact starts at every 2 weeks.
    @discardableResult
    func toggle(_ id: UUID) -> Bool {
        guard loadState == .loaded, !isSaving, !isFinished,
              contacts.contains(where: { $0.id == id }) else { return false }
        if selection[id] != nil {
            selection[id] = nil
            statusMessage = nil
            return true
        }
        guard selection.count < Self.maxSelection else {
            statusMessage = Self.limitMessage
            statusIsProblem = true
            announce(Self.limitMessage)
            return false
        }
        selection[id] = Self.defaultCadenceDays
        statusMessage = nil
        return true
    }

    /// Changes the cadence of a picked contact. Ignored for one that isn't
    /// picked, for a value below 1 day (`updateTracking` would refuse it),
    /// while a save is writing, and once the screen is finished.
    func setCadence(_ days: Int, for id: UUID) {
        guard selection[id] != nil, days >= 1, !isSaving, !isFinished else { return }
        selection[id] = days
        statusMessage = nil
    }

    // MARK: - Finishing

    /// Writes the picks. Returns `true` when nothing is left to save, so the
    /// screen can leave; on `false` the screen stays, the message says why, and
    /// nothing the user picked is lost.
    ///
    /// Picks and cadence changes are ignored while this runs, and it writes a
    /// snapshot of the picks taken at the start, so what it marks as saved is
    /// exactly what it wrote. `baseline` follows each write as it lands: after
    /// a write that throws, earlier writes stay (there is no rollback), the
    /// screen shows them as saved, and Done offers what is left.
    ///
    /// A contact archived since the list loaded is dropped from the screen.
    /// Whether it was picked or unpicked, its write can't land, so it is named
    /// in the result and never counted as saved.
    @discardableResult
    func save() async -> Bool {
        // While locked it writes nothing, keeps the picks and opens the
        // paywall, which is the message. The trial can end while it is open.
        guard canSave, entitlement?.allowsChange() ?? true else { return false }
        savesStarted += 1
        isSaving = true
        defer { isSaving = false }
        statusMessage = nil

        let target = selection
        var vanished: [Contact] = []
        var landedIds: [UUID] = []
        var saveError: (any Error)?
        do {
            for contact in contacts where target[contact.id] != baseline[contact.id] {
                let landed = try await repository.updateTracking(id: contact.id, cadenceDays: target[contact.id])
                if landed {
                    baseline[contact.id] = target[contact.id]
                    landedIds.append(contact.id)
                } else {
                    vanished.append(contact)
                }
            }
        } catch {
            saveError = error
        }
        // Writes that landed stay landed (no rollback), so they are scheduled
        // even when a later write threw.
        if !landedIds.isEmpty { await onSaved(landedIds) }
        if let error = saveError {
            Self.log.error("failed to save starter contacts: \(error, privacy: .private)")
            // Best effort: take the store's word for what is tracked. If this
            // read fails too, `baseline` already holds every write that landed.
            await resync()
            statusMessage = Self.saveFailedMessage
            statusIsProblem = true
            announce(Self.saveFailedMessage)
            return false
        }
        guard !vanished.isEmpty else {
            isFinished = true
            announce(savedAnnouncement())
            return true
        }
        let gone = Set(vanished.map(\.id))
        contacts.removeAll { gone.contains($0.id) }
        selection = selection.filter { !gone.contains($0.key) }
        baseline = baseline.filter { !gone.contains($0.key) }
        let names = ListFormatter.localizedString(byJoining: vanished.map(\.displayName))
        let verb = vanished.count == 1 ? "is" : "are"
        let result = "\(savedAnnouncement()) \(names) \(verb) no longer in your contacts."
        statusMessage = result
        statusIsProblem = false
        announce(result)
        isFinished = !hasUnsavedChanges
        // The caller may leave the screen now, so only VoiceOver hears this message.
        return isFinished
    }

    /// Leaves without writing. Drops any unsaved picks so a screen that stays
    /// mounted (Settings) doesn't keep showing them. Returns `false`, and
    /// changes nothing, while a save is writing or once the screen is
    /// finished, so the caller must not leave.
    @discardableResult
    func skip() -> Bool {
        guard !isSaving, !isFinished else { return false }
        selection = baseline
        statusMessage = nil
        isFinished = true
        return true
    }

    // MARK: - Private

    /// Re-reads the store after a failed or partial save, so `baseline` matches
    /// what is really tracked and the next Save writes the right difference.
    /// If this read fails too, the old baseline stays: a retry rewrites the
    /// same values, which is harmless.
    private func resync() async {
        guard let snapshot = await readSnapshot() else { return }
        apply(snapshot)
    }

    private struct Snapshot {
        let offered: [Contact]
        let tracked: [UUID: Int]
    }

    private func readSnapshot() async -> Snapshot? {
        do {
            // The diagnostics read, so one unreadable row doesn't hide every
            // other contact (R50).
            let report = try await repository.fetchAllWithDiagnostics()
            let active = report.contacts.filter(\.isActive)
            let grouping = ContactGrouping(groups: try await groups?.fetchAll() ?? [], cards: active)
            let offered = active.filter { !grouping.isAbsorbed($0.id) }.sorted { lhs, rhs in
                let order = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            var tracked: [UUID: Int] = [:]
            for contact in offered where contact.isCadenceEligible {
                tracked[contact.id] = contact.cadenceDays
            }
            return Snapshot(offered: offered, tracked: tracked)
        } catch {
            Self.log.error("failed to load starter contacts: \(error, privacy: .private)")
            return nil
        }
    }

    private func apply(_ snapshot: Snapshot) {
        contacts = snapshot.offered
        baseline = snapshot.tracked
        if hasLoaded {
            let offeredIds = Set(snapshot.offered.map(\.id))
            selection = selection.filter { offeredIds.contains($0.key) }
        } else {
            selection = snapshot.tracked
            hasLoaded = true
        }
    }

    private func savedAnnouncement() -> String {
        switch selection.count {
        case 0: "Saved. No one is picked."
        case 1: "Saved. Keeping in touch with 1 person."
        default: "Saved. Keeping in touch with \(selection.count) people."
        }
    }
}
