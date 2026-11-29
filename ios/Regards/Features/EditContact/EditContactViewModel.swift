import Foundation
import Observation
import SwiftUI

/// State behind the Edit Contact form (ARCHITECTURE.md §7 write-back, §10
/// item 5). It loads the system card, holds the rows the user types into, and
/// saves only what changed: `edit` is the diff between the loaded card and
/// the rows, and `ContactsWriting.save` applies it to a fresh read.
///
/// The Contacts write is the point of success. After it, the local mirror is
/// refreshed from the card the store kept (with the reconciler's own rule)
/// and the pass runs for this contact, so a reminder names the new name. A
/// failure in either of those is logged and the save still reports success:
/// the store-change reconcile and the next full pass catch up.
@Observable @MainActor
public final class EditContactViewModel {
    public enum State: Equatable {
        case loading
        case form
        case accessOff(ContactsAuthorizationStatus)
        case contactNotFound
        /// The card read failed for another reason. The screen offers Try again.
        case loadFailed
        case saving
        /// The rows keep what the user typed.
        case saveFailed(ContactsWriteError)
    }

    /// The one button an access problem can offer. None for `.restricted`,
    /// where neither button could change anything.
    public enum AccessAction: Equatable {
        case openSettings
        case allowAccess
    }

    public private(set) var state: State = .loading
    /// The access status the last load read. The not-found state offers Open
    /// Settings only under Limited, where the user can share the contact.
    public private(set) var accessStatus: ContactsAuthorizationStatus = .notDetermined
    /// Set when Save refuses a blank name.
    public private(set) var nameMessage: String?
    /// Set when the user leaves the screen while a save is in flight (R13).
    /// The save still finishes, and the screen must not dismiss again.
    public private(set) var leftDuringSave = false

    public var givenName = ""
    public var familyName = ""
    public var phones: [ContactCard.Entry] = []
    public var emails: [ContactCard.Entry] = []

    /// The Regards-local notes, shown read-only.
    public let notes: String

    private var base: ContactCard?
    private let contactId: UUID
    private let identifier: String
    private let writer: any ContactsWriting
    private let contacts: any ContactRepository
    /// Read at save time for the user's default channel (R58), which an
    /// unchosen channel follows.
    private let profile: any UserProfileRepository
    private let runPass: @MainActor (UUID) async throws -> Void
    /// Speaks a refused or failed save, whose message appears away from the
    /// Save button VoiceOver is on.
    private let announce: @MainActor (String) -> Void
    /// Nil when the launch has no billing, which never locks (TF-14).
    private let entitlement: EntitlementStore?
    private static let log = RegardsLogger.feature("EditContact")

    static let blankNameMessage = "Add a first or last name."
    /// Spoken for a save that fails after the user left the screen, where
    /// the banner's "Your changes are still here" would be wrong.
    static let failedAfterLeavingMessage = "Couldn't save your changes to Contacts."

    /// Internal, not public: `EntitlementStore` is internal.
    init(
        contact: Contact,
        writer: any ContactsWriting,
        contacts: any ContactRepository,
        profile: any UserProfileRepository,
        runPass: @escaping @MainActor (UUID) async throws -> Void,
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
        entitlement: EntitlementStore? = nil
    ) {
        self.contactId = contact.id
        self.identifier = contact.systemContactRef
        self.notes = contact.notes
        self.writer = writer
        self.contacts = contacts
        self.profile = profile
        self.runPass = runPass
        self.announce = announce
        self.entitlement = entitlement
    }

    /// True while the trial has ended (TF-14). Save's label and hint read it.
    var isLocked: Bool { entitlement?.isLocked ?? false }

    /// The write gate. False while locked, and then the paywall opens.
    func allowsChange() -> Bool { entitlement?.allowsChange() ?? true }

    /// The rows as a card, for the diff.
    private var form: ContactCard {
        ContactCard(givenName: givenName, familyName: familyName, phones: phones, emails: emails)
    }

    /// What Save would write. Empty before the card loads.
    public var edit: ContactCardEdit {
        guard let base else { return ContactCardEdit() }
        return ContactCardEdit.diff(base: base, form: form)
    }

    public var isDirty: Bool { !edit.isEmpty }

    public var isSaving: Bool { state == .saving }

    /// True while the screen replaces Back with Cancel or Close. A save
    /// clears `isDirty` once Contacts returns the card, and the mirror
    /// refresh and the pass still run after that, so Close must stay up
    /// until the save ends. Back in that window would skip `leaveDuringSave`
    /// and the screen would dismiss twice.
    public var replacesBack: Bool { isDirty || isSaving }

    /// Reads the card once. Later calls keep the rows, so a screen that
    /// reappears (a tab switch) never loses what the user typed.
    public func load() async {
        guard base == nil else { return }
        state = .loading
        let status = await writer.authorization()
        accessStatus = status
        guard status == .authorized || status == .limited else {
            state = .accessOff(status)
            return
        }
        do {
            guard let card = try await writer.fetchCard(identifier: identifier) else {
                state = .contactNotFound
                return
            }
            show(card)
            state = .form
        } catch {
            switch ContactsWriteError(mapping: error) {
            case .accessOff(let status):
                accessStatus = status
                state = .accessOff(status)
            case .contactNotFound:
                state = .contactNotFound
            case .saveFailed:
                Self.log.error("card read failed: \(String(describing: type(of: error)), privacy: .public)")
                state = .loadFailed
            }
        }
    }

    /// Reads the card again when the screen is blocked by access or a card
    /// it couldn't find. Called when the app becomes active, so a contact
    /// shared in Settings (Limited) shows up on return. A loaded form is
    /// never reloaded.
    public func reloadIfBlocked() async {
        switch state {
        case .accessOff, .contactNotFound: await load()
        default: return
        }
    }

    /// Asks for Contacts access (the system prompt), then reads the card.
    public func allowAccess() async {
        do {
            _ = try await writer.requestAccess()
        } catch {
            Self.log.error("contacts request failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        await load()
    }

    public func addPhone() {
        phones.append(ContactCard.Entry(id: nil, labelText: "mobile", value: ""))
    }

    public func addEmail() {
        emails.append(ContactCard.Entry(id: nil, labelText: "home", value: ""))
    }

    /// The value of a phone (`isPhone`) or email row. "" for an index past
    /// the end: a save can shorten the rows while a field for a dropped row
    /// is still on screen, and its binding must not trap.
    public func rowValue(isPhone: Bool, at index: Int) -> String {
        let rows = isPhone ? phones : emails
        return rows.indices.contains(index) ? rows[index].value : ""
    }

    /// Sets a row's value. Does nothing for an index past the end.
    public func setRowValue(_ value: String, isPhone: Bool, at index: Int) {
        if isPhone {
            if phones.indices.contains(index) { phones[index].value = value }
        } else if emails.indices.contains(index) {
            emails[index].value = value
        }
    }

    /// Saves the edited fields to Contacts. Returns true when Contacts kept
    /// the edit. A second call while one is saving, a clean form, or a name
    /// the user cleared on a card that had one returns false without a write.
    /// While locked it opens the paywall and keeps every typed value, so the
    /// same Save writes after the unlock.
    @discardableResult
    public func save() async -> Bool {
        guard !isSaving, base != nil else { return false }
        let edit = self.edit
        guard !edit.isEmpty else { return false }
        guard allowsChange() else { return false }
        if let base, Self.clearsTheName(base: base, givenName: givenName, familyName: familyName) {
            nameMessage = Self.blankNameMessage
            announce(Self.blankNameMessage)
            return false
        }
        nameMessage = nil
        state = .saving
        let saved: ContactCard
        do {
            saved = try await writer.save(identifier: identifier, edit: edit)
        } catch {
            let failure = ContactsWriteError(mapping: error)
            state = .saveFailed(failure)
            announce(leftDuringSave ? Self.failedAfterLeavingMessage : EditContactScreen.saveFailedMessage(failure))
            return false
        }
        show(saved)
        await refreshMirror(from: saved)
        do {
            try await runPass(contactId)
        } catch {
            Self.log.error("pass after save failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        // Still `.saving` until here, so the form stays disabled while the
        // mirror write and the pass run. Text typed in that window would be
        // lost when the screen dismisses.
        state = .form
        return true
    }

    /// The screen's Close while saving: the user leaves, and the save they
    /// asked for runs to the end (the mirror refresh and the pass included).
    /// Does nothing when no save is in flight.
    public func leaveDuringSave() {
        guard isSaving else { return }
        leftDuringSave = true
    }

    /// True when the loaded card had a name and both name fields are now
    /// blank. A card with no name (a company card) stays saveable.
    nonisolated static func clearsTheName(base: ContactCard, givenName: String, familyName: String) -> Bool {
        let isBlank = { (value: String) in value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hadName = !isBlank(base.givenName) || !isBlank(base.familyName)
        return hadName && isBlank(givenName) && isBlank(familyName)
    }

    /// The button an access-off state offers.
    nonisolated static func accessAction(for status: ContactsAuthorizationStatus) -> AccessAction? {
        switch status {
        case .notDetermined: return .allowAccess
        case .denied, .limited: return .openSettings
        case .restricted, .authorized: return nil
        }
    }

    private func show(_ card: ContactCard) {
        base = card
        givenName = card.givenName
        familyName = card.familyName
        phones = card.phones
        emails = card.emails
    }

    /// Writes the card the store kept into the local mirror with the
    /// reconciler's refresh rule, field-scoped so a concurrent write to the
    /// row (Caught up, a pass) isn't reverted (R51). The channel is computed
    /// from `existing`, so it moves only by compare-and-set against that read:
    /// a pick on Contact Detail's channel sheet that lands in between is kept
    /// with its chosen mark (R58).
    private func refreshMirror(from card: ContactCard) async {
        do {
            guard let existing = try await contacts.fetch(id: contactId) else { return }
            let system = SystemContact(
                identifier: identifier,
                givenName: card.givenName,
                familyName: card.familyName,
                phoneNumbers: card.phones.map(\.value),
                emailAddresses: card.emails.map(\.value)
            )
            // `now` only stamps fields of the mapped contact that `refreshed` drops.
            var updated = ContactsReconciler.refreshed(existing, with: system, now: Date())
            let defaultChannel: Channel
            do {
                defaultChannel = try await profile.fetch().defaultChannel
            } catch {
                // `.sms` is the schema default, as the import uses on a
                // failed profile read.
                Self.log.error("default channel read failed: \(String(describing: type(of: error)), privacy: .public)")
                defaultChannel = .sms
            }
            let newChannel = Self.channelAfterEdit(
                existing: existing, refreshed: &updated, defaultChannel: defaultChannel
            )
            try await contacts.updateReconciledFields(
                id: contactId,
                fields: ReconciledContactFields(
                    displayName: updated.displayName,
                    givenName: updated.givenName,
                    phoneNumbers: updated.phoneNumbers,
                    emailAddresses: updated.emailAddresses,
                    preferredChannelValue: updated.preferredChannelValue,
                    archivedAt: updated.archivedAt,
                    channelChange: PreferredChannelChange(
                        from: existing,
                        channel: newChannel?.channel ?? existing.preferredChannel,
                        value: newChannel?.value ?? updated.preferredChannelValue,
                        chosen: newChannel == nil && existing.preferredChannelIsChosen
                    )
                )
            )
        } catch {
            Self.log.error("mirror write after save failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// The reconciler keeps an empty channel value empty, so background
    /// passes stay idempotent. An edit here is the user adding or removing
    /// the number or address the channel needs, so when the refreshed value
    /// is empty the card fills it. A chosen channel keeps itself when the
    /// card can fill it. Otherwise the channel is what `defaultChannel`
    /// derives for the card (the importer's and Settings' rule, R58), as
    /// "Use default" does. The same channel with a value is set on
    /// `refreshed`. A different channel, or a chosen channel the card can no
    /// longer fill, is returned to write with the chosen mark cleared. Nil
    /// when nothing changes.
    nonisolated static func channelAfterEdit(
        existing: Contact,
        refreshed: inout Contact,
        defaultChannel: Channel
    ) -> (channel: Channel, value: String)? {
        guard refreshed.preferredChannelValue.isEmpty,
              Channel.defaultChoices.contains(existing.preferredChannel) else { return nil }
        if existing.preferredChannelIsChosen {
            let own = ChannelCatalog.derivedPreferred(
                phoneNumbers: refreshed.phoneNumbers,
                emailAddresses: refreshed.emailAddresses,
                defaultChannel: existing.preferredChannel
            )
            if own.channel == existing.preferredChannel, !own.value.isEmpty {
                refreshed.preferredChannelValue = own.value
                return nil
            }
            return ChannelCatalog.derivedPreferred(
                phoneNumbers: refreshed.phoneNumbers,
                emailAddresses: refreshed.emailAddresses,
                defaultChannel: defaultChannel
            )
        }
        let derived = ChannelCatalog.derivedPreferred(
            phoneNumbers: refreshed.phoneNumbers,
            emailAddresses: refreshed.emailAddresses,
            defaultChannel: defaultChannel
        )
        guard !derived.value.isEmpty else { return nil }
        guard derived.channel != existing.preferredChannel else {
            refreshed.preferredChannelValue = derived.value
            return nil
        }
        return derived
    }
}
