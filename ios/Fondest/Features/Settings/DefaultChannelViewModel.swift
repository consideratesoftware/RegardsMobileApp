import Foundation
import Observation

/// State behind the Settings "Default channel" row (R58, TF-08 slice 4).
///
/// Choosing a new default rewrites every contact the user didn't choose a
/// channel for, archived ones too (a restored contact keeps its channel),
/// whose channel is what
/// the old default derives for that contact's card (a channel the user never
/// chose, so it is still "from their contact card"). Each rewrite is a
/// compare-and-set on the channel and writes the channel and its value
/// together, because a phone channel and Email take different values. The
/// profile is saved only after every contact write, so a failure leaves the
/// stored default unchanged and choosing again finishes the job (a contact
/// already rewritten no longer matches the old derivation and is skipped).
/// The pass runs last: §9 "channel change → run". A locked choice (TF-14)
/// opens the paywall, writes nothing and keeps the stored default.
@Observable @MainActor
public final class DefaultChannelViewModel {
    /// Nil until the first read, so the row never shows a default the store
    /// hasn't confirmed.
    public private(set) var selection: Channel?
    /// Set when the last choice didn't finish. Cleared by the next choice.
    public private(set) var errorMessage: String?
    public private(set) var isSaving = false

    public static let errorText = "Couldn't change the default channel. Try again."

    private let profile: any UserProfileRepository
    private let contacts: any ContactRepository
    private let reschedule: @MainActor () async throws -> Void
    /// Waits for a contact import or reconcile pass in flight. True when one
    /// was running.
    private let waitForReconciliation: @MainActor () async -> Bool
    /// Nil gives no lock.
    private let entitlement: EntitlementStore?
    private static let log = FondestLogger.feature("DefaultChannel")

    init(
        profile: any UserProfileRepository,
        contacts: any ContactRepository,
        reschedule: @escaping @MainActor () async throws -> Void,
        waitForReconciliation: @escaping @MainActor () async -> Bool = { false },
        entitlement: EntitlementStore? = nil
    ) {
        self.profile = profile
        self.contacts = contacts
        self.reschedule = reschedule
        self.waitForReconciliation = waitForReconciliation
        self.entitlement = entitlement
    }

    public func load() async {
        guard !isSaving else { return }
        do {
            selection = try await profile.fetch().defaultChannel
        } catch {
            Self.log.error("default channel read failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Applies a choice. Returns true when the new default is stored.
    @discardableResult
    public func choose(_ channel: Channel) async -> Bool {
        // While locked it writes nothing and opens the paywall. `selection`
        // stays on the stored default, so the picker reads it back. The trial
        // can end while the row is on screen.
        guard !isSaving, Channel.defaultChoices.contains(channel),
              entitlement?.allowsChange() ?? true else { return false }
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            var stored = try await profile.fetch()
            let old = stored.defaultChannel
            guard old != channel else {
                selection = old
                return true
            }
            _ = await waitForReconciliation()
            try await rewrite(from: old, to: channel)
            stored.defaultChannel = channel
            try await profile.save(stored)
            selection = channel
            // A pass that ran, or is still running, while the first rewrite
            // or the save was in flight added contacts under the old default.
            // Wait for it, then rewrite again whether or not one was running.
            // The rewrite skips contacts already on the new default.
            _ = await waitForReconciliation()
            do {
                try await rewrite(from: old, to: channel)
            } catch {
                let errorType = String(describing: type(of: error))
                Self.log.error("default channel catch-up failed: \(errorType, privacy: .public)")
            }
        } catch {
            Self.log.error("default channel change failed: \(String(describing: type(of: error)), privacy: .public)")
            errorMessage = Self.errorText
            await resyncSelection()
            return false
        }
        do {
            try await reschedule()
        } catch {
            // The default is stored. The next foreground pass catches up.
            let errorType = String(describing: type(of: error))
            Self.log.error("reschedule after default change failed: \(errorType, privacy: .public)")
        }
        return true
    }

    private func rewrite(from old: Channel, to channel: Channel) async throws {
        // One corrupt row must not fail the change for every other contact.
        // The read skips it and leaves it as stored (R50).
        let report = try await contacts.fetchAllWithDiagnostics()
        for diagnostic in report.corrupted {
            Self.log.error("""
                skipped unreadable contact row \(diagnostic.rawId, privacy: .private): \
                \(diagnostic.reason, privacy: .private)
                """)
        }
        // A channel the user chose stays (R58). The compare-and-set refuses
        // it too, for a pick that lands after this read.
        for contact in report.contacts where !contact.preferredChannelIsChosen {
            let before = ChannelCatalog.derivedPreferred(
                phoneNumbers: contact.phoneNumbers, emailAddresses: contact.emailAddresses, defaultChannel: old
            )
            guard contact.preferredChannel == before.channel else { continue }
            let after = ChannelCatalog.derivedPreferred(
                phoneNumbers: contact.phoneNumbers, emailAddresses: contact.emailAddresses, defaultChannel: channel
            )
            guard after != (contact.preferredChannel, contact.preferredChannelValue) else { continue }
            try await contacts.updatePreferredChannel(
                id: contact.id, expected: contact.preferredChannel, channel: after.channel, value: after.value
            )
        }
    }

    /// Puts the picker back on the stored default after a failure.
    private func resyncSelection() async {
        if let stored = try? await profile.fetch().defaultChannel { selection = stored }
    }
}
