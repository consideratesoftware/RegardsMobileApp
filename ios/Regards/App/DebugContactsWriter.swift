import Foundation

#if DEBUG
/// The in-memory `ContactsWriting` the mock and first-launch UI-test
/// runtimes use, so no UI test writes the simulator's address book.
/// `REGARDS_UI_TEST_CONTACTS_WRITE=denied` reports access off, `=fails`
/// makes every save throw while the stored card stays as it was, and `=slow`
/// holds every save for 4 seconds before it works.
///
/// An actor because the Edit Contact form and the UI-test launch share one
/// instance, and its card table changes on every save.
actor DebugContactsWriter: ContactsWriting {
    enum Mode: Equatable {
        case works
        case denied
        case fails
        case slow

        init(environment: [String: String]) {
            switch environment["REGARDS_UI_TEST_CONTACTS_WRITE"] {
            case "denied": self = .denied
            case "fails": self = .fails
            case "slow": self = .slow
            default: self = .works
            }
        }
    }

    private let mode: Mode
    private var cards: [String: ContactCard]
    private var nextEntryNumber = 1

    /// The one instance the UI-test runtimes share, or nil for any other
    /// launch (which writes the real address book).
    static let forCurrentProcess: DebugContactsWriter? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--regards-mock-runtime")
            || arguments.contains("--regards-first-launch-runtime") else { return nil }
        return DebugContactsWriter(mode: Mode(environment: ProcessInfo.processInfo.environment))
    }()

    init(mode: Mode, cards: [String: ContactCard] = [:]) {
        self.mode = mode
        self.cards = cards
    }

    /// Adds a card for `contact` built from what the mirror stores, unless
    /// one is already there: the display name split at the first space, the
    /// stored phones (or a phone channel's value when none are stored) and
    /// the stored emails.
    func seed(from contact: Contact) {
        guard cards[contact.systemContactRef] == nil else { return }
        let name = contact.displayName.split(separator: " ", maxSplits: 1).map(String.init)
        var phones = contact.phoneNumbers
        if phones.isEmpty,
           ChannelCatalog.metadata(for: contact.preferredChannel).valueKind == .phoneE164,
           !contact.preferredChannelValue.isEmpty {
            phones = [contact.preferredChannelValue]
        }
        cards[contact.systemContactRef] = ContactCard(
            givenName: name.first ?? "",
            familyName: name.count > 1 ? name[1] : "",
            phones: phones.map { newEntry(value: $0, labelText: "mobile") },
            emails: contact.emailAddresses.map { newEntry(value: $0, labelText: "home") }
        )
    }

    func authorization() async -> ContactsAuthorizationStatus {
        mode == .denied ? .denied : .authorized
    }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        await authorization()
    }

    func fetchCard(identifier: String) async throws -> ContactCard? {
        if mode == .denied { throw ContactsWriteError.accessOff(.denied) }
        return cards[identifier]
    }

    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard {
        switch mode {
        case .denied: throw ContactsWriteError.accessOff(.denied)
        case .fails: throw ContactsWriteError.saveFailed
        case .slow: try await Task.sleep(for: .seconds(4))
        case .works: break
        }
        guard let current = cards[identifier] else { throw ContactsWriteError.contactNotFound }
        var saved = current.applying(edit)
        // Give each new entry an id and label, as the store would.
        saved.phones = saved.phones.map { $0.id == nil ? newEntry(value: $0.value, labelText: "mobile") : $0 }
        saved.emails = saved.emails.map { $0.id == nil ? newEntry(value: $0.value, labelText: "home") : $0 }
        cards[identifier] = saved
        return saved
    }

    private func newEntry(value: String, labelText: String) -> ContactCard.Entry {
        defer { nextEntryNumber += 1 }
        return ContactCard.Entry(id: "debug-entry-\(nextEntryNumber)", labelText: labelText, value: value)
    }
}

/// The shared `DebugContactsWriter` for one Edit Contact form. It seeds the
/// card from `contact` before every read or save, so the form opens on what
/// the mirror stores. Seeding keeps a card that is already there.
struct SeededDebugContactsWriter: ContactsWriting {
    let writer: DebugContactsWriter
    let contact: Contact

    func authorization() async -> ContactsAuthorizationStatus {
        await writer.authorization()
    }

    func requestAccess() async throws -> ContactsAuthorizationStatus {
        try await writer.requestAccess()
    }

    func fetchCard(identifier: String) async throws -> ContactCard? {
        await writer.seed(from: contact)
        return try await writer.fetchCard(identifier: identifier)
    }

    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard {
        await writer.seed(from: contact)
        return try await writer.save(identifier: identifier, edit: edit)
    }
}
#endif
