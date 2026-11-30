import SwiftUI

/// What the user sees when opening a channel does not work. One OK button;
/// every message says what failed and, where it matters, that nothing was
/// logged.
struct ChannelAlert: Equatable {
    let title: String
    let message: String

    static let missingContact = ChannelAlert(
        title: "Couldn't open this contact",
        message: "Fondest couldn't load this contact. Try again."
    )
}

/// Opens a contact's preferred channel and, only when iOS reports the open
/// succeeded (not for tel: and facetime:), records it as an interaction (ARCHITECTURE.md §8, §10, R11).
/// Overdue, Upcoming and Contact Detail all go through here, so a tap does the
/// same thing on every screen.
@MainActor
enum ChannelAction {

    /// Returns the alert to show, or nil when the open succeeded and was
    /// recorded. `record` runs only after `deepLinker.open` returns true, so a
    /// failed open never writes.
    ///
    /// `canOpen` is asked for `.discord` only (§8): it is the one channel
    /// whose scheme is declared in `LSApplicationQueriesSchemes`.
    ///
    /// `recordsInteraction` is false while the trial has ended (TF-14): the
    /// app still opens, but nothing is logged, so the contact stays overdue.
    static func perform(
        channel: Channel,
        value: String,
        name: String,
        deepLinker: DeepLinker,
        recordsInteraction: Bool = true,
        record: @MainActor () async throws -> Void
    ) async -> ChannelAlert? {
        guard let phrase = channel.actionPhrase(for: name) else {
            return ChannelAlert(
                title: "In person",
                message: "\(name)'s preferred channel is in person, so there's no app to open. "
                    + "Mark them caught up after you talk."
            )
        }
        let title = "Couldn't \(phrase)"
        guard let url = DeepLinkBuilder.build(channel: channel, value: value) else {
            return ChannelAlert(
                title: title,
                message: "Fondest has no valid \(valueNoun(for: channel)) for \(name). Nothing was logged."
            )
        }
        if channel == .discord, !deepLinker.canOpen(url) {
            return ChannelAlert(
                title: title,
                message: "Discord isn't installed on this iPhone. Nothing was logged."
            )
        }
        guard await deepLinker.open(url) else {
            return ChannelAlert(title: title, message: "This iPhone couldn't open it. Nothing was logged.")
        }
        // iOS shows its own Call/Cancel prompt for tel: and facetime:, and
        // `open` returns true before the user chooses. A Cancel would log a
        // contact that never happened, so these two leave the contact for the
        // user to mark caught up.
        guard channel.recordsOnOpen, recordsInteraction else { return nil }
        do {
            try await record()
            return nil
        } catch {
            return ChannelAlert(
                title: "Couldn't log this",
                message: "\(channel.displayName) opened, but Fondest couldn't record it. "
                    + "Mark \(name) caught up when you're done."
            )
        }
    }

    /// What VoiceOver hears after a row tap opens a channel and the row
    /// leaves the list. nil for a channel that records nothing on open, so
    /// the row stays and there is nothing to announce.
    static func openedAnnouncement(channel: Channel, name: String) -> String? {
        guard channel.recordsOnOpen else { return nil }
        return "Opened \(channel.displayName) for \(name). Marked caught up"
    }

    /// The shared view-model path: fetch the contact fresh (the value may
    /// have changed since the list loaded), then `perform`, recording through
    /// the scheduling pass so the cadence row clears in the same lock span.
    static func open(
        contactId: UUID,
        contacts: any ContactRepository,
        scheduler: SchedulingPass,
        deepLinker: DeepLinker,
        recordsInteraction: Bool = true
    ) async -> ChannelAlert? {
        let fetched: Contact?
        do {
            fetched = try await contacts.fetch(id: contactId)
        } catch {
            fetched = nil
        }
        guard let contact = fetched, contact.isActive else { return .missingContact }
        let channel = contact.preferredChannel
        return await perform(
            channel: channel,
            value: contact.preferredChannelValue,
            name: contact.displayName,
            deepLinker: deepLinker,
            recordsInteraction: recordsInteraction,
            record: { try await scheduler.recordInteraction(contactId: contactId, .opened(channel)) }
        )
    }

    private static func valueNoun(for channel: Channel) -> String {
        switch ChannelCatalog.metadata(for: channel).valueKind {
        case .phoneE164:                return "phone number"
        case .phoneOrEmail:             return "phone number or email address"
        case .email:                    return "email address"
        case .handle:                   return "username"
        case .vanityOrURL:              return "profile name or link"
        case .usernameWithOptionalID:   return "username"
        case .arbitraryURL:             return "link"
        case .none:                     return "contact detail"
        }
    }
}

extension Channel {
    /// False for the channels iOS confirms before acting (tel:, facetime:):
    /// a successful open does not mean the user reached the contact.
    var recordsOnOpen: Bool { self != .phoneCall && self != .facetime }

    /// The VoiceOver hint for an Overdue or Upcoming row. `countsAsCaughtUp`
    /// is false while the trial has ended, when an open logs nothing.
    func rowTapHint(for name: String, countsAsCaughtUp: Bool = true) -> String {
        guard let phrase = actionPhrase(for: name) else { return "Double-tap to see how to reach \(name) in person." }
        guard recordsOnOpen else { return "Double-tap to \(phrase). Then mark them caught up." }
        guard countsAsCaughtUp else { return "Double-tap to \(phrase). Unlock to count it as caught up." }
        return "Double-tap to \(phrase). Counts as caught up."
    }
}

extension View {
    /// A native alert with one OK button for a failed channel open. Native
    /// `.alert`, not a custom sheet, for the reasons in `OverdueScreen`'s
    /// history: its buttons are always in the accessibility tree.
    func channelAlert(_ alert: Binding<ChannelAlert?>) -> some View {
        self.alert(
            alert.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { alert.wrappedValue != nil },
                set: { isPresented in
                    if !isPresented { alert.wrappedValue = nil }
                }
            ),
            presenting: alert.wrappedValue
        ) { _ in
            Button("OK") { alert.wrappedValue = nil }
        } message: { shown in
            Text(shown.message)
        }
    }
}
