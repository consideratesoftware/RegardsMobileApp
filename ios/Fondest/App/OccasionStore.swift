import Foundation

/// The occasion source SchedulingPass reads (§9 "Annual recurrence", §9a):
/// birthdays and dates from Contacts, and birthdays from the device
/// calendars. In memory only, keyed by `systemContactRef`, never persisted
/// (§7). The coordinator calls `refresh()` before each of its passes, outside
/// the pass lock. Every pass entry that reads occasions awaits `loadIfNeeded()`
/// before it takes the lock, and the pass reads the cache through
/// `occasions(for:)`, so the lock never spans a Contacts or EventKit read (R66).
///
/// Invariants:
/// 1. `occasions(for:)` reads only the cache and awaits no source.
///    `loadIfNeeded()` runs one refresh until each source has had one good
///    read, so a pass that starts before the first read lands (a cold launch,
///    a notification action) waits for it outside the lock, and never takes
///    "not read yet" for "no occasions" and cancels rows. A read that throws
///    doesn't count, so a failed first read is tried again by the next entry.
///    Until a source's first good read lands, `unknownSources()` names it,
///    and the pass leaves every occasion row and request that source could
///    have written alone, so a failed read never cancels a reminder. A
///    source leaves the unknown set only by a good read, except at an erase
///    (`reset()`), when no row of it remains to hold.
/// 2. A source without permission gives nothing. Contacts needs `.authorized`
///    or `.limited`; Calendar needs `.fullAccess`. A read that throws keeps
///    that source's last good result.
/// 3. Per card and kind, a Contacts date drops the Calendar one.
/// 4. `refresh()` never asks for a permission.
/// 5. Each refresh takes a generation number, and an older read never
///    overwrites a newer one.
///
/// An actor because a refresh and the pass's reads interleave across tasks.
public actor OccasionStore {
    private let contacts: any ContactsSource
    private let calendar: (any CalendarSource)?
    private let clock: @Sendable () -> Date

    /// Contacts dates per `systemContactRef`, birthday included.
    private var contactsDates: [String: [ContactDate]] = [:]
    /// Folded Contacts display name to the refs that carry it, for the
    /// Calendar title match.
    private var refsByName: [String: Set<String>] = [:]
    private var calendarBirthdays: [CalendarBirthday] = []
    private var contactsLoaded = false
    private var calendarLoaded = false
    private var generation = 0
    private var contactsGeneration = 0
    private var calendarGeneration = 0

    public init(
        contacts: any ContactsSource,
        calendar: (any CalendarSource)?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.contacts = contacts
        self.calendar = calendar
        self.clock = clock
    }

    /// Reads both sources again. Never prompts (invariant 4).
    public func refresh() async {
        generation += 1
        let mine = generation
        // An older read skipped here lost to a newer good one, so that source is loaded already.
        if let read = await readContacts(), mine > contactsGeneration {
            contactsGeneration = mine
            contactsDates = read.dates
            refsByName = read.names
            contactsLoaded = true
        }
        if let read = await readCalendar(), mine > calendarGeneration {
            calendarGeneration = mine
            calendarBirthdays = read
            calendarLoaded = true
        }
    }

    /// Refreshes unless each source has had one good read (invariant 1). The pass awaits this outside its lock.
    public func loadIfNeeded() async {
        if !contactsLoaded || !calendarLoaded { await refresh() }
    }

    /// Delete everything (TF-15): forgets both sources, so the next entry reads
    /// them again. The generation bump makes a refresh already in flight an
    /// older read (invariant 5), so it can't write its result back.
    public func reset() {
        generation += 1
        contactsGeneration = generation
        calendarGeneration = generation
        contactsDates = [:]
        refsByName = [:]
        calendarBirthdays = []
        contactsLoaded = false
        calendarLoaded = false
    }

    /// The sources with no known result this launch: no good read yet, and the last read failed or is still
    /// running (invariant 1). A source without permission is known and empty (invariant 2). Until `reset()`, a
    /// source only leaves this set, so a pass that reads it before `occasions(for:)` never takes an unknown source for empty.
    public func unknownSources() -> Set<OccasionSource> {
        var unknown: Set<OccasionSource> = []
        if !contactsLoaded { unknown.insert(.contacts) }
        if !calendarLoaded { unknown.insert(.calendar) }
        return unknown
    }

    /// The occasions of `cards`, under each card's id, from the cache only (invariant 1).
    public func occasions(for cards: [Contact]) -> [ContactOccasion] {
        var result: [ContactOccasion] = []
        for card in cards {
            for date in contactsDates[card.systemContactRef] ?? [] {
                result.append(ContactOccasion(
                    contactId: card.id, kind: date.kind, monthDay: date.monthDay, label: date.label, source: .contacts))
            }
        }
        let hasContactsBirthday = Set(result.filter { $0.kind == .birthday }.map(\.contactId))
        for birthday in calendarBirthdays {
            guard let owner = owner(of: birthday, among: cards), !hasContactsBirthday.contains(owner.id) else {
                continue
            }
            let occasion = ContactOccasion(
                contactId: owner.id, kind: .birthday, monthDay: birthday.monthDay, source: .calendar)
            if !result.contains(occasion) { result.append(occasion) }
        }
        return result
    }

    /// The card a Calendar birthday belongs to. An event that names a Contacts
    /// identifier matches that card. Else its title must be "<name>'s
    /// birthday" for a Contacts display name. A name that more than one ref
    /// carries is kept only when every matched card is active and in one
    /// group; it goes to the lowest id, and the pass moves it to the face.
    private func owner(of birthday: CalendarBirthday, among cards: [Contact]) -> Contact? {
        let refs: Set<String>
        if let identifier = birthday.contactIdentifier {
            refs = [identifier]
        } else if let name = Self.birthdayName(inTitle: birthday.title) {
            refs = refsByName[name] ?? []
        } else {
            return nil
        }
        let matched = cards.filter { refs.contains($0.systemContactRef) }
        if refs.count == 1 { return matched.first }
        guard matched.count == refs.count,
              matched.allSatisfy(\.isActive),
              let group = matched.first?.contactGroupId,
              matched.allSatisfy({ $0.contactGroupId == group })
        else { return nil }
        return matched.min { $0.id.uuidString < $1.id.uuidString }
    }

    /// Nil when Contacts access is off or the read throws.
    private func readContacts() async -> (dates: [String: [ContactDate]], names: [String: Set<String>])? {
        let status = await contacts.currentAuthorization()
        guard status == .authorized || status == .limited else { return ([:], [:]) }
        // `try?`: a failed read keeps the last good result (invariant 2); the
        // next refresh reads again.
        guard let read = try? await contacts.fetchAllContacts() else { return nil }
        var dates: [String: [ContactDate]] = [:]
        var names: [String: Set<String>] = [:]
        for contact in read {
            var found = contact.dates
            if let birthday = contact.birthday,
               let month = birthday.month, let day = birthday.day,
               let monthDay = MonthDay.make(month: month, day: day) {
                found.insert(ContactDate(kind: .birthday, monthDay: monthDay), at: 0)
            }
            if !found.isEmpty { dates[contact.identifier] = found }
            let name = Self.fold(contact.displayName)
            if !name.isEmpty { names[name, default: []].insert(contact.identifier) }
        }
        return (dates, names)
    }

    /// Nil when the read throws; empty without a source or full access.
    private func readCalendar() async -> [CalendarBirthday]? {
        guard let calendar, await calendar.currentAuthorization() == .fullAccess else { return [] }
        let range = CalendarBirthday.readRange(now: clock(), timeZone: .current)
        // `try?`: a failed read keeps the last good result (invariant 2).
        return try? await calendar.fetchBirthdays(from: range.start, to: range.end)
    }

    /// The folded name in "<name>'s birthday", or nil for any other title.
    static func birthdayName(inTitle title: String) -> String? {
        let folded = fold(title)
        let suffix = "'s birthday"
        guard folded.hasSuffix(suffix) else { return nil }
        let name = String(folded.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Case and diacritics folded, a curly apostrophe made straight, and
    /// outer whitespace trimmed.
    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
