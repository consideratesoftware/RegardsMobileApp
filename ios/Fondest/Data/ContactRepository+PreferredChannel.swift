import Foundation

public extension ContactRepository {
    /// Fallback for in-memory test fakes: fetch, compare, upsert. The real
    /// backends override it with one atomic write.
    @discardableResult
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool {
        guard var contact = try await fetch(id: id), contact.preferredChannel == expected,
              !contact.preferredChannelIsChosen else { return false }
        contact.preferredChannel = channel
        contact.preferredChannelValue = value
        try await upsert(contact)
        return true
    }

    /// Fallback for in-memory test fakes, same shape as the one above: fetch,
    /// set the 3 channel fields, upsert. Matches only an active contact. The
    /// real backends override it with one write.
    @discardableResult
    func choosePreferredChannel(id: UUID, channel: Channel, value: String, chosen: Bool) async throws -> Bool {
        guard var contact = try await fetch(id: id), contact.isActive else { return false }
        contact.preferredChannel = channel
        contact.preferredChannelValue = value
        contact.preferredChannelIsChosen = chosen
        try await upsert(contact)
        return true
    }
}
