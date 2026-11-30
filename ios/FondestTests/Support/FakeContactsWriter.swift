import Foundation
@testable import Regards

/// A scripted `ContactsWriting` for the Edit Contact unit tests. It records
/// every edit it receives. A save applies the edit with the Domain rule
/// unless a test scripts an error or the exact card the store returns (for
/// example a phone number the store reformatted).
///
/// `@unchecked Sendable`: every stored property is read and written only
/// inside `lock`.
final class FakeContactsWriter: ContactsWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var status: ContactsAuthorizationStatus
    private var statusAfterRequest: ContactsAuthorizationStatus?
    private var cards: [String: ContactCard]
    private var saveError: ContactsWriteError?
    private var savedCard: ContactCard?
    private var edits: [(identifier: String, edit: ContactCardEdit)] = []

    init(status: ContactsAuthorizationStatus = .authorized, cards: [String: ContactCard] = [:]) {
        self.status = status
        self.cards = cards
    }

    /// The edits `save` received, in order.
    var receivedEdits: [(identifier: String, edit: ContactCardEdit)] { lock.withLock { edits } }

    func setStatus(_ newStatus: ContactsAuthorizationStatus) { lock.withLock { status = newStatus } }

    /// What the next `requestAccess()` grants.
    func grantOnRequest(_ newStatus: ContactsAuthorizationStatus) { lock.withLock { statusAfterRequest = newStatus } }

    /// Puts a card in the store, as sharing it under Limited access does.
    func setCard(_ card: ContactCard, for identifier: String) { lock.withLock { cards[identifier] = card } }

    /// Nil makes saves succeed again.
    func failSaves(with error: ContactsWriteError?) { lock.withLock { saveError = error } }

    /// The card every later successful save returns and stores.
    func returnOnSave(_ card: ContactCard) { lock.withLock { savedCard = card } }

    func authorization() async -> ContactsAuthorizationStatus { lock.withLock { status } }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        lock.withLock {
            if let statusAfterRequest { status = statusAfterRequest }
            return status
        }
    }

    func fetchCard(identifier: String) async throws -> ContactCard? {
        try lock.withLock {
            guard status == .authorized || status == .limited else { throw ContactsWriteError.accessOff(status) }
            return cards[identifier]
        }
    }

    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard {
        try lock.withLock {
            edits.append((identifier, edit))
            guard status == .authorized || status == .limited else { throw ContactsWriteError.accessOff(status) }
            if let saveError { throw saveError }
            guard let current = cards[identifier] else { throw ContactsWriteError.contactNotFound }
            let saved = savedCard ?? current.applying(edit)
            cards[identifier] = saved
            return saved
        }
    }
}
