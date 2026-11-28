import Foundation

public extension ContactRepository {
    /// Fallback for in-memory test fakes: fetch, compare, upsert. The real
    /// backends override it with one atomic write.
    @discardableResult
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool {
        guard var contact = try await fetch(id: id), contact.preferredChannel == expected else { return false }
        contact.preferredChannel = channel
        contact.preferredChannelValue = value
        try await upsert(contact)
        return true
    }
}
