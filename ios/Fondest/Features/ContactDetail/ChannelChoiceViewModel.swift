import Foundation
import Observation

/// State behind Contact Detail's channel sheet (R58, §10 item 4).
///
/// The options are "Use default", each `Channel.defaultChoices` channel this
/// contact's stored phones and emails can fill, and In person. A channel the
/// card can't fill would open nothing, so it isn't offered. Picking a channel
/// marks it chosen, so a later default change leaves it alone. "Use default"
/// clears the mark and takes what the stored default derives for this card.
/// Every pick runs the pass for this contact (§9 "channel change → run").
///
/// Its own type, not part of `ContactDetailViewModel`, because that model's
/// members are private and many tests build it.
@Observable @MainActor
public final class ChannelChoiceViewModel {
    public enum Option: Hashable, Sendable {
        case useDefault
        case channel(Channel)
    }

    public let options: [Option]
    /// The option that matches the contact's stored channel when the sheet
    /// opened.
    public let selected: Option
    /// The stored default, nil until `load()` reads it. Only the "Use default"
    /// label shows it; a pick reads the default again.
    public private(set) var defaultChannel: Channel?
    public private(set) var isSaving = false

    private let contactId: UUID
    private let contacts: any ContactRepository
    private let profile: any UserProfileRepository
    private let runPass: @MainActor (UUID) async throws -> Void
    /// Nil gives today's behavior: no lock (TF-14).
    private let entitlement: EntitlementStore?
    private static let log = FondestLogger.feature("ChannelChoice")

    /// Not `public`: `EntitlementStore` is internal.
    init(
        contact: Contact,
        contacts: any ContactRepository,
        profile: any UserProfileRepository,
        runPass: @escaping @MainActor (UUID) async throws -> Void,
        entitlement: EntitlementStore? = nil
    ) {
        self.contactId = contact.id
        self.entitlement = entitlement
        self.contacts = contacts
        self.profile = profile
        self.runPass = runPass
        self.options = [.useDefault]
            + Self.fillableChannels(phoneNumbers: contact.phoneNumbers, emailAddresses: contact.emailAddresses)
                .map(Option.channel)
            + [.channel(.inPerson)]
        self.selected = contact.preferredChannelIsChosen ? .channel(contact.preferredChannel) : .useDefault
    }

    /// The `defaultChoices` channels whose derivation on this card gives that
    /// same channel with a value, in `defaultChoices` order.
    nonisolated static func fillableChannels(phoneNumbers: [String], emailAddresses: [String]) -> [Channel] {
        Channel.defaultChoices.filter { channel in
            let derived = ChannelCatalog.derivedPreferred(
                phoneNumbers: phoneNumbers, emailAddresses: emailAddresses, defaultChannel: channel
            )
            return derived.channel == channel && !derived.value.isEmpty
        }
    }

    public func load() async {
        do {
            defaultChannel = try await profile.fetch().defaultChannel
        } catch {
            Self.log.error("default channel read failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    public func label(for option: Option) -> String {
        switch option {
        case .useDefault:
            guard let defaultChannel else { return "Use default" }
            return "Use default (\(defaultChannel.displayName))"
        case .channel(let channel):
            return channel.displayName
        }
    }

    /// Writes the pick, then runs the pass for this contact. Returns the
    /// channel now stored, or nil when nothing was written. A pass failure
    /// after the write still returns the channel: the pick is stored, and the
    /// next foreground pass catches up. While locked it writes nothing and
    /// opens the paywall: the trial can end while the sheet is open.
    public func choose(_ option: Option) async -> Channel? {
        guard !isSaving, entitlement?.allowsChange() ?? true else { return nil }
        isSaving = true
        defer { isSaving = false }
        let stored: Channel
        do {
            // Read the contact again so the value comes from its current
            // phones and emails, not the ones the sheet opened with.
            guard let contact = try await contacts.fetch(id: contactId) else { return nil }
            let pick: (channel: Channel, value: String)
            let chosen: Bool
            switch option {
            case .useDefault:
                pick = ChannelCatalog.derivedPreferred(
                    phoneNumbers: contact.phoneNumbers, emailAddresses: contact.emailAddresses,
                    defaultChannel: try await profile.fetch().defaultChannel
                )
                chosen = false
            case .channel(.inPerson):
                pick = (.inPerson, "")
                chosen = true
            case .channel(let channel):
                let derived = ChannelCatalog.derivedPreferred(
                    phoneNumbers: contact.phoneNumbers, emailAddresses: contact.emailAddresses,
                    defaultChannel: channel
                )
                // The card changed since the sheet opened and can't fill this
                // channel any more.
                guard derived.channel == channel, !derived.value.isEmpty else { return nil }
                pick = derived
                chosen = true
            }
            guard try await contacts.choosePreferredChannel(
                id: contactId, channel: pick.channel, value: pick.value, chosen: chosen
            ) else { return nil }
            stored = pick.channel
        } catch {
            Self.log.error("channel choice failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
        do {
            try await runPass(contactId)
        } catch {
            let errorType = String(describing: type(of: error))
            Self.log.error("pass after channel choice failed: \(errorType, privacy: .public)")
        }
        return stored
    }

    /// What VoiceOver hears after a pick.
    nonisolated static func announcement(for stored: Channel?) -> String {
        guard let stored else { return "Couldn't change the channel." }
        return "Preferred channel set to \(stored.displayName)."
    }
}
