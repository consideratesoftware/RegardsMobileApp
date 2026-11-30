import Foundation
import Testing
@testable import Fondest

/// TF-09 (§7 write-back): the Edit Contact diff names only the fields the
/// user changed, and applying it onto the card read at save time changes
/// nothing else.
struct ContactCardEditTests {
    private typealias Entry = ContactCard.Entry

    private static let mobile = Entry(id: "p1", label: "_$!<Mobile>!$_", labelText: "mobile", value: "+15551230001")
    private static let work = Entry(id: "p2", label: "_$!<Work>!$_", labelText: "work", value: "+15551230002")
    private static let home = Entry(id: "e1", label: "_$!<Home>!$_", labelText: "home", value: "leia@example.com")

    private static let base = ContactCard(
        givenName: "Leia", familyName: "Organa", phones: [mobile, work], emails: [home])

    @Test("A form the user didn't touch gives an empty diff")
    func diffOfAnUntouchedFormIsEmpty() {
        let edit = ContactCardEdit.diff(base: Self.base, form: Self.base)
        #expect(edit == ContactCardEdit())
        #expect(edit.isEmpty)
    }

    @Test("A value stored with spaces that the user didn't touch is not an edit")
    func untouchedValueWithStoredWhitespaceIsNotAnEdit() {
        let base = ContactCard(
            givenName: "Leia ", familyName: "Organa",
            phones: [Entry(id: "p1", value: " +15551234567")])
        #expect(ContactCardEdit.diff(base: base, form: base).isEmpty)
    }

    @Test("A first-name edit names only the first name, trimmed")
    func givenNameEditNamesOnlyGivenName() {
        var form = Self.base
        form.givenName = "  Leia Amidala "
        let edit = ContactCardEdit.diff(base: Self.base, form: form)
        #expect(edit == ContactCardEdit(givenName: "Leia Amidala"))
        #expect(edit.familyName == nil)
        #expect(edit.phones == nil)
        #expect(edit.emails == nil)
    }

    @Test("A cleared existing row is a remove, and a row missing from the form is too")
    func clearedExistingRowIsARemove() {
        var form = Self.base
        form.phones[1].value = "   "
        form.emails = []
        let edit = ContactCardEdit.diff(base: Self.base, form: form)
        #expect(edit.phones == [.remove(id: "p2")])
        #expect(edit.emails == [.remove(id: "e1")])
        #expect(edit.givenName == nil)
    }

    @Test("A blank new row is ignored, and a filled one is an add")
    func blankNewRowIsIgnored() {
        var form = Self.base
        form.phones.append(Entry(id: nil, value: "  "))
        #expect(ContactCardEdit.diff(base: Self.base, form: form).isEmpty)

        form.emails.append(Entry(id: nil, value: " han@example.com "))
        let edit = ContactCardEdit.diff(base: Self.base, form: form)
        #expect(edit == ContactCardEdit(emails: [.add(value: "han@example.com")]))
    }

    @Test("Changing one phone keeps the other entries' ids and labels")
    func phoneChangeKeepsOtherEntriesIdsAndLabels() {
        var form = Self.base
        form.phones[0].value = "+15559990000"
        let edit = ContactCardEdit.diff(base: Self.base, form: form)
        #expect(edit == ContactCardEdit(phones: [.change(id: "p1", value: "+15559990000")]))

        let saved = Self.base.applying(edit)
        let expected = Entry(id: "p1", label: Self.mobile.label, labelText: "mobile", value: "+15559990000")
        #expect(saved.phones[0] == expected)
        #expect(saved.phones[1] == Self.work)
        #expect(saved.emails == Self.base.emails)
        #expect(saved.givenName == "Leia")
        #expect(saved.familyName == "Organa")
    }

    @Test("An entry added elsewhere since the form loaded is kept")
    func entryAddedElsewhereSinceLoadSurvives() {
        var form = Self.base
        form.phones[0].value = "+15559990000"
        let edit = ContactCardEdit.diff(base: Self.base, form: form)

        let addedElsewhere = Entry(id: "p3", label: "_$!<Home>!$_", labelText: "home", value: "+15551230003")
        var current = Self.base
        current.phones.append(addedElsewhere)
        let saved = current.applying(edit)
        #expect(saved.phones.map(\.id) == ["p1", "p2", "p3"])
        #expect(saved.phones[2] == addedElsewhere)
    }

    @Test("A change to an entry deleted elsewhere is appended, so the typed text is kept")
    func changedEntryDeletedElsewhereIsAppended() {
        var form = Self.base
        form.phones[0].value = "+15559990000"
        let edit = ContactCardEdit.diff(base: Self.base, form: form)

        var current = Self.base
        current.phones.removeFirst()
        let saved = current.applying(edit)
        #expect(saved.phones == [Self.work, Entry(id: nil, value: "+15559990000")])
    }

    @Test("Applying an empty edit gives the same card")
    func applyingAnEmptyEditIsIdentity() {
        #expect(Self.base.applying(ContactCardEdit()) == Self.base)
        let current = ContactCard(givenName: "", familyName: "")
        #expect(current.applying(ContactCardEdit()) == current)
    }

    @Test("Applying an edit never removes or changes an entry the edit doesn't name")
    func applyingNeverRemovesAnUnnamedEntry() {
        let currents: [ContactCard] = [
            Self.base,
            ContactCard(givenName: "", familyName: ""),
            ContactCard(givenName: "Han", familyName: "", phones: [Self.work], emails: []),
            ContactCard(
                givenName: "Leia", familyName: "Organa",
                phones: [Self.mobile, Self.work, Entry(id: "p9", value: "+15551239999")],
                emails: [Self.home, Entry(id: "e9", value: "x@example.com")]),
        ]
        let edits: [ContactCardEdit] = [
            ContactCardEdit(),
            ContactCardEdit(givenName: "Ben"),
            ContactCardEdit(familyName: ""),
            ContactCardEdit(phones: [.change(id: "p1", value: "+15550000000")]),
            ContactCardEdit(phones: [.remove(id: "p2"), .add(value: "+15550000001")]),
            ContactCardEdit(phones: [.change(id: "gone", value: "+15550000002")], emails: [.remove(id: "e1")]),
            ContactCardEdit(emails: [.add(value: "new@example.com"), .change(id: "e9", value: "y@example.com")]),
        ]
        for current in currents {
            for edit in edits {
                let saved = current.applying(edit)
                Self.expectOnlyNamedEntriesChange(current.phones, saved.phones, edit.phones ?? [])
                Self.expectOnlyNamedEntriesChange(current.emails, saved.emails, edit.emails ?? [])
                #expect(saved.givenName == (edit.givenName ?? current.givenName))
                #expect(saved.familyName == (edit.familyName ?? current.familyName))
            }
        }
    }

    private static func expectOnlyNamedEntriesChange(
        _ before: [Entry], _ after: [Entry], _ edits: [ContactCardEdit.EntryEdit]
    ) {
        var removed: Set<String> = []
        var changed: [String: String] = [:]
        for edit in edits {
            switch edit {
            case let .remove(id): removed.insert(id)
            case let .change(id, value): changed[id] = value
            case .add: break
            }
        }
        for entry in before {
            guard let id = entry.id, !removed.contains(id) else { continue }
            var expected = entry
            if let value = changed[id] { expected.value = value }
            #expect(after.contains(expected), "entry \(id) was dropped or changed")
        }
        for entry in after where entry.id != nil {
            #expect(!removed.contains(entry.id ?? ""), "a removed entry survived")
        }
    }
}
