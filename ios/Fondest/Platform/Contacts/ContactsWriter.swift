import Foundation
import Contacts

/// Why a Contacts read or write for the Edit Contact form failed.
public enum ContactsWriteError: Error, Sendable, Equatable {
    /// Contacts access is off. The status says which state the form shows.
    case accessOff(ContactsAuthorizationStatus)
    /// The contact is gone, or Limited access doesn't share it with the app.
    case contactNotFound
    /// Any other store failure. The form keeps what the user typed.
    case saveFailed

    /// Maps an error from `CNContactStore` (or one this file already threw).
    public init(mapping error: any Error) {
        if let error = error as? ContactsWriteError {
            self = error
            return
        }
        guard let error = error as? CNError else {
            self = .saveFailed
            return
        }
        switch error.code {
        case .authorizationDenied:
            self = .accessOff(.denied)
        case .recordDoesNotExist, .recordIdentifierInvalid:
            self = .contactNotFound
        default:
            self = .saveFailed
        }
    }
}

/// The write path to the user's address book (ARCHITECTURE.md §7 write-back,
/// §11 item 1). A protocol with 1 production type because `CNContactStore` is
/// sealed and can't be faked, while the Edit Contact form, a DEBUG UI-test
/// writer and the unit-test fake all need the seam. Kept apart from
/// `ContactsSource` so its many fakes stay unchanged.
public protocol ContactsWriting: Sendable {
    func authorization() async -> ContactsAuthorizationStatus
    func requestAccess() async throws -> ContactsAuthorizationStatus
    /// The card for `identifier`, or nil when the store has no such contact
    /// (or Limited access doesn't share it).
    func fetchCard(identifier: String) async throws -> ContactCard?
    /// Applies `edit` to a fresh read of the contact, saves it with one
    /// `CNSaveRequest.update`, and returns the card the store kept. Throws a
    /// `ContactsWriteError`. Never adds or deletes a contact.
    func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard
}

/// `ContactsWriting` backed by a real `CNContactStore`.
///
/// `@unchecked Sendable` for the same reason as `CNContactsSource`: Apple
/// documents `CNContactStore` as safe to use from any thread but hasn't
/// annotated it `Sendable`. `store` is the only stored property and is never
/// reassigned.
public struct CNContactsWriter: ContactsWriting, @unchecked Sendable {
    private let store: CNContactStore

    /// The only keys the writer reads: the edited fields plus the identifier.
    /// A save then can't touch a field it never fetched. Computed because
    /// `CNKeyDescriptor` isn't `Sendable`, so a stored static can't be shared.
    private static var keys: [any CNKeyDescriptor] {
        [
            CNContactIdentifierKey,
            CNContactGivenNameKey,
            CNContactFamilyNameKey,
            CNContactPhoneNumbersKey,
            CNContactEmailAddressesKey,
        ].map { $0 as any CNKeyDescriptor }
    }

    public init(store: CNContactStore = CNContactStore()) {
        self.store = store
    }

    public func authorization() async -> ContactsAuthorizationStatus {
        await CNContactsSource(store: store).currentAuthorization()
    }

    public func requestAccess() async throws -> ContactsAuthorizationStatus {
        try await CNContactsSource(store: store).requestAccess()
    }

    public func fetchCard(identifier: String) async throws -> ContactCard? {
        try await checkAccess()
        do {
            // Off the cooperative pool, like every store call here (R25):
            // `unifiedContact` blocks while it reads the database.
            return try await runOffCooperativePool {
                Self.card(from: try store.unifiedContact(withIdentifier: identifier, keysToFetch: Self.keys))
            }
        } catch {
            let mapped = ContactsWriteError(mapping: error)
            if mapped == .contactNotFound { return nil }
            throw mapped
        }
    }

    public func save(identifier: String, edit: ContactCardEdit) async throws -> ContactCard {
        try await checkAccess()
        do {
            return try await runOffCooperativePool {
                let fetched = try store.unifiedContact(withIdentifier: identifier, keysToFetch: Self.keys)
                if edit.isEmpty { return Self.card(from: fetched) }
                guard let contact = fetched.mutableCopy() as? CNMutableContact else {
                    throw ContactsWriteError.saveFailed
                }
                Self.apply(edit, to: contact)
                let request = CNSaveRequest()
                request.update(contact)
                try store.execute(request)
                // Re-fetch so the caller sees what the store kept (§7), for
                // example a phone number the store reformatted.
                return Self.card(from: try store.unifiedContact(withIdentifier: identifier, keysToFetch: Self.keys))
            }
        } catch {
            throw ContactsWriteError(mapping: error)
        }
    }

    private func checkAccess() async throws {
        let status = await authorization()
        guard status == .authorized || status == .limited else {
            throw ContactsWriteError.accessOff(status)
        }
    }

    /// Applies `edit` to `contact` with the Domain rule `ContactCard.applying`,
    /// so the address-book write and the tested rule can't drift apart. Only
    /// the properties `edit` names are assigned. In a phone or email list,
    /// an unchanged entry keeps its original `CNLabeledValue`, a changed one
    /// uses `settingValue` (same identifier and label), and an added one gets
    /// the mobile or home label.
    static func apply(_ edit: ContactCardEdit, to contact: CNMutableContact) {
        let result = card(from: contact).applying(edit)
        if edit.givenName != nil { contact.givenName = result.givenName }
        if edit.familyName != nil { contact.familyName = result.familyName }
        if edit.phones != nil {
            let originals = contact.phoneNumbers
            contact.phoneNumbers = result.phones.map { entry in
                guard let original = originals.first(where: { $0.identifier == entry.id }) else {
                    let number = CNPhoneNumber(stringValue: entry.value)
                    return CNLabeledValue(label: CNLabelPhoneNumberMobile, value: number)
                }
                if original.value.stringValue == entry.value { return original }
                return original.settingValue(CNPhoneNumber(stringValue: entry.value))
            }
        }
        if edit.emails != nil {
            let originals = contact.emailAddresses
            contact.emailAddresses = result.emails.map { entry in
                guard let original = originals.first(where: { $0.identifier == entry.id }) else {
                    return CNLabeledValue(label: CNLabelHome, value: entry.value as NSString)
                }
                if original.value as String == entry.value { return original }
                return original.settingValue(entry.value as NSString)
            }
        }
    }

    static func card(from contact: CNContact) -> ContactCard {
        ContactCard(
            givenName: contact.givenName,
            familyName: contact.familyName,
            phones: contact.phoneNumbers.map { labeled in
                ContactCard.Entry(
                    id: labeled.identifier, label: labeled.label,
                    labelText: labelText(labeled.label), value: labeled.value.stringValue)
            },
            emails: contact.emailAddresses.map { labeled in
                ContactCard.Entry(
                    id: labeled.identifier, label: labeled.label,
                    labelText: labelText(labeled.label), value: labeled.value as String)
            }
        )
    }

    private static func labelText(_ label: String?) -> String {
        guard let label else { return "" }
        return CNLabeledValue<NSString>.localizedString(forLabel: label)
    }
}
