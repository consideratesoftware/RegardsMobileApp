import Foundation

/// A compare-and-set on the 3 channel columns (R58), carried by
/// `ReconciledContactFields.channelChange` for the Edit Contact save and the
/// reconciler's refresh. Both compute the channel from a row they read before
/// the write, and a pick on Contact Detail's channel sheet can land in
/// between. So the change is applied only while the stored channel, value
/// and chosen mark still equal the `expected` ones, inside the same write as
/// the other fields.
public struct PreferredChannelChange: Sendable, Equatable {
    public let expectedChannel: Channel
    public let expectedValue: String
    public let expectedChosen: Bool
    public let channel: Channel
    public let value: String
    public let chosen: Bool

    /// From the row the change was computed from, to the new channel state.
    public init(from existing: Contact, channel: Channel, value: String, chosen: Bool) {
        self.expectedChannel = existing.preferredChannel
        self.expectedValue = existing.preferredChannelValue
        self.expectedChosen = existing.preferredChannelIsChosen
        self.channel = channel
        self.value = value
        self.chosen = chosen
    }
}

extension ReconciledContactFields {
    /// The channel part of the write for the 2 in-memory backends (the
    /// protocol fallback and `MockStore`): `channelChange` when set and still
    /// matching, else `preferredChannelValue` as given. `GRDBContactRepository`
    /// does the same in SQL.
    func applyChannel(to contact: inout Contact) {
        guard let change = channelChange else {
            contact.preferredChannelValue = preferredChannelValue
            return
        }
        guard contact.preferredChannel == change.expectedChannel,
              contact.preferredChannelValue == change.expectedValue,
              contact.preferredChannelIsChosen == change.expectedChosen else { return }
        contact.preferredChannel = change.channel
        contact.preferredChannelValue = change.value
        contact.preferredChannelIsChosen = change.chosen
    }
}
