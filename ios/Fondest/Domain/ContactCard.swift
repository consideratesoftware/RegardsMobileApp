import Foundation

/// The system-contact fields the Edit Contact form edits (ARCHITECTURE.md §7
/// write-back, §10 item 5): first name, last name, phones and emails. A
/// platform-neutral copy of a `CNContact`, so the only-edited-fields rule
/// below stays pure and testable.
public struct ContactCard: Sendable, Equatable {
    /// One phone number or email address on the card.
    public struct Entry: Sendable, Equatable {
        /// The `CNLabeledValue.identifier`. Nil for a row the user added in
        /// the form that the store hasn't saved yet.
        public var id: String?
        /// The raw Contacts label, such as `_$!<Mobile>!$_`. Nil when unset.
        public var label: String?
        /// The label as the user reads it ("mobile"), set by the Platform layer.
        public var labelText: String
        public var value: String

        public init(id: String?, label: String? = nil, labelText: String = "", value: String) {
            self.id = id
            self.label = label
            self.labelText = labelText
            self.value = value
        }
    }

    public var givenName: String
    public var familyName: String
    public var phones: [Entry]
    public var emails: [Entry]

    public init(givenName: String, familyName: String, phones: [Entry] = [], emails: [Entry] = []) {
        self.givenName = givenName
        self.familyName = familyName
        self.phones = phones
        self.emails = emails
    }

    /// This card with `edit` applied. It changes only the fields `edit`
    /// names, and inside a phone or email list only the entries it names by
    /// id. An entry added elsewhere since the form loaded is kept. A change
    /// to an id that no longer exists is appended as a new entry, so typed
    /// text is never dropped and nothing the user did not remove is removed.
    public func applying(_ edit: ContactCardEdit) -> ContactCard {
        var result = self
        if let givenName = edit.givenName { result.givenName = givenName }
        if let familyName = edit.familyName { result.familyName = familyName }
        if let phones = edit.phones { result.phones = Self.applying(phones, to: self.phones) }
        if let emails = edit.emails { result.emails = Self.applying(emails, to: self.emails) }
        return result
    }

    private static func applying(_ edits: [ContactCardEdit.EntryEdit], to entries: [Entry]) -> [Entry] {
        var result = entries
        for edit in edits {
            switch edit {
            case let .change(id, value):
                if let index = result.firstIndex(where: { $0.id == id }) {
                    result[index].value = value
                } else {
                    result.append(Entry(id: nil, value: value))
                }
            case let .remove(id):
                result.removeAll { $0.id == id }
            case let .add(value):
                result.append(Entry(id: nil, value: value))
            }
        }
        return result
    }
}

/// What the user changed in the Edit Contact form. Nil means untouched, and
/// an untouched field is never written to Contacts (§7 "only fields the user
/// explicitly edited").
public struct ContactCardEdit: Sendable, Equatable {
    /// One change to a phone or email list, matched by `CNLabeledValue`
    /// identifier.
    public enum EntryEdit: Sendable, Equatable {
        case change(id: String, value: String)
        case remove(id: String)
        case add(value: String)
    }

    public var givenName: String?
    public var familyName: String?
    public var phones: [EntryEdit]?
    public var emails: [EntryEdit]?

    public init(
        givenName: String? = nil,
        familyName: String? = nil,
        phones: [EntryEdit]? = nil,
        emails: [EntryEdit]? = nil
    ) {
        self.givenName = givenName
        self.familyName = familyName
        self.phones = phones
        self.emails = emails
    }

    /// True when the edit names no field.
    public var isEmpty: Bool {
        givenName == nil && familyName == nil && phones == nil && emails == nil
    }

    /// The fields the user changed between `base` (the card the form loaded)
    /// and `form` (what the form holds now). Both sides are trimmed before
    /// they are compared, so a value stored with leading or trailing spaces
    /// that the user didn't touch is not an edit. An existing row that is
    /// cleared, or missing from the form, is a `.remove`. A blank new row is
    /// ignored.
    public static func diff(base: ContactCard, form: ContactCard) -> ContactCardEdit {
        ContactCardEdit(
            givenName: changed(base.givenName, form.givenName),
            familyName: changed(base.familyName, form.familyName),
            phones: diff(base: base.phones, form: form.phones),
            emails: diff(base: base.emails, form: form.emails)
        )
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func changed(_ base: String, _ form: String) -> String? {
        trimmed(form) == trimmed(base) ? nil : trimmed(form)
    }

    private static func diff(base: [ContactCard.Entry], form: [ContactCard.Entry]) -> [EntryEdit]? {
        var edits: [EntryEdit] = []
        for entry in base {
            guard let id = entry.id else { continue }
            guard let row = form.first(where: { $0.id == id }), !trimmed(row.value).isEmpty else {
                edits.append(.remove(id: id))
                continue
            }
            if let value = changed(entry.value, row.value) { edits.append(.change(id: id, value: value)) }
        }
        for row in form where !trimmed(row.value).isEmpty {
            let isInBase = row.id.map { id in base.contains { $0.id == id } } ?? false
            if !isInBase { edits.append(.add(value: trimmed(row.value))) }
        }
        return edits.isEmpty ? nil : edits
    }
}
