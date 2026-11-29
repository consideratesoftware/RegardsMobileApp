import Foundation
import Testing
@testable import Regards

/// The Contact Detail "Reminder window" row and its Change button exist only
/// for a contact that can have a cadence reminder: tracked, with a cadence of
/// at least 1 day, and not archived (the same gate Snooze uses). A window
/// means nothing for any other contact.
///
/// The gate is `ContactDetailViewModel.canEditReminderWindow`, which the
/// Contact Detail screen reads to show the row. The same gate covers the
/// Next reminder row and the zero-capacity badge (TF-07g), which the tests
/// at the end pin with the calendar on America/Los_Angeles.
private let gateNow = Date(timeIntervalSince1970: 1_800_000_000)
private let gateZone = "America/Los_Angeles"

@MainActor
struct ContactDetailViewModelWindowGateTests {

    enum Case: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case trackedWithCadence
        case untrackedWithCadence
        case trackedWithoutCadence
        case trackedWithZeroCadence
        case archived

        var testDescription: String { rawValue }

        var canEdit: Bool { self == .trackedWithCadence }

        private var cadenceDays: Int? {
            switch self {
            case .trackedWithoutCadence: nil
            case .trackedWithZeroCadence: 0
            default: 14
            }
        }

        func contact() -> Contact {
            Contact(
                systemContactRef: "window-gate-\(rawValue)",
                displayName: "Gate \(rawValue)",
                tracked: self != .untrackedWithCadence,
                cadenceDays: cadenceDays,
                lastInteractedAt: gateNow.addingTimeInterval(-86_400),
                archivedAt: self == .archived ? gateNow.addingTimeInterval(-3_600) : nil
            )
        }
    }

    private static func loadedViewModel(for contact: Contact) async -> ContactDetailViewModel {
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { gateNow }
            ),
            clock: { gateNow }
        )
        await viewModel.load()
        return viewModel
    }

    @Test("The reminder-window row is offered only for a tracked, non-archived contact with a cadence",
          arguments: Case.allCases)
    func windowRowGate(scenario: Case) async throws {
        let viewModel = await Self.loadedViewModel(for: scenario.contact())

        #expect(viewModel.canEditReminderWindow == scenario.canEdit)
    }

    @Test("Before the contact loads there is no reminder-window row")
    func noWindowRowBeforeLoad() {
        let contact = Case.trackedWithCadence.contact()
        let contacts = StubContactRepository([contact])
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: SchedulingPass(
                reminders: StubReminderRepository(),
                contacts: contacts,
                interactions: StubInteractionRepository(),
                window: FixedReminderWindowRepository(),
                occasions: { _ in [] },
                clock: { gateNow }
            ),
            clock: { gateNow }
        )

        #expect(!viewModel.canEditReminderWindow)
    }

    @Test("A tracked contact with a cadence of 0 days is never summarized as overdue")
    func zeroCadenceContactIsNotOverdue() async {
        let contact = Case.trackedWithZeroCadence.contact()
        let viewModel = await Self.loadedViewModel(for: contact)

        #expect(viewModel.overdueSummary.isOverdue == false)
        #expect(viewModel.overdueSummary.days == 0)
    }

    // MARK: - Next reminder and the zero-capacity badge (TF-07g)

    private static var laCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: gateZone) ?? .gmt
        return calendar
    }

    /// Every day 18:00-19:00 in Los Angeles; `quiet` 17:00-20:00 covers the range, so no cadence slot exists.
    private static func window(zeroCapacity: Bool = false) -> ReminderWindow {
        ReminderWindow(
            allowedDays: .allDays,
            allowedTimeRanges: [TimeRange(start: TimeOfDay(hour: 18), end: TimeOfDay(hour: 19))],
            quietHours: zeroCapacity ? TimeRange(start: TimeOfDay(hour: 17), end: TimeOfDay(hour: 20)) : nil,
            timezoneIdentifier: gateZone
        )
    }

    private struct Scheduled {
        let viewModel: ContactDetailViewModel
        let contacts: StubContactRepository
        let reminders: StubReminderRepository
        let scheduler: SchedulingPass
    }

    /// A pass over a `StubReminderRepository` that serves the snapshot from `contacts`. The bare stub has no
    /// snapshot, so its `fetchSchedule()` throws and the pass would write nothing. The window under test is
    /// the stub's `window:`, because the pass reads the global window from the snapshot.
    private static func scheduled(_ contact: Contact, clock: MutableClock = MutableClock(gateNow)) -> Scheduled {
        let contacts = StubContactRepository([contact])
        let reminders = StubReminderRepository(schedule: contacts, window: window())
        let now: @Sendable () -> Date = { clock.now() }
        let scheduler = SchedulingPass(
            reminders: reminders,
            contacts: contacts,
            interactions: StubInteractionRepository(),
            window: FixedReminderWindowRepository(),
            occasions: { _ in [] },
            clock: now
        )
        let viewModel = ContactDetailViewModel(
            contactId: contact.id,
            contacts: contacts,
            interactionsRepo: StubInteractionRepository(),
            scheduler: scheduler,
            clock: now,
            calendar: laCalendar
        )
        return Scheduled(viewModel: viewModel, contacts: contacts, reminders: reminders, scheduler: scheduler)
    }

    private static func cadenceRow(_ reminders: StubReminderRepository, _ contact: Contact) async throws
        -> ScheduledReminder {
        let id = SchedulingPass.reminderID(contactId: contact.id, kind: .cadence)
        return try #require(try await reminders.fetchSchedule().reminders.first { $0.id == id })
    }

    @Test("The Next reminder row shows the persisted cadence slot")
    func nextReminderShowsThePersistedSlot() async throws {
        let contact = Case.trackedWithCadence.contact()
        let setup = Self.scheduled(contact)
        try await setup.scheduler.runFull()

        await setup.viewModel.load()

        let row = try await Self.cadenceRow(setup.reminders, contact)
        #expect(row.state == .pending)
        #expect(row.scheduledFor > gateNow)
        #expect(setup.viewModel.nextReminderLabel
            == ContactDetailViewModel.nextReminderText(for: row.scheduledFor, now: gateNow, calendar: Self.laCalendar))
    }

    /// `TimelineView(.explicit([date]))` re-reads the label at the slot with no reload, so the label itself
    /// must turn nil once the clock reaches the date.
    @Test("The Next reminder label turns nil when the clock reaches the slot")
    func nextReminderHidesWhenTheSlotPasses() async throws {
        let clock = MutableClock(gateNow)
        let setup = Self.scheduled(Case.trackedWithCadence.contact(), clock: clock)
        try await setup.scheduler.runFull()
        await setup.viewModel.load()
        let date = try #require(setup.viewModel.nextReminderDate)
        #expect(setup.viewModel.nextReminderLabel != nil)

        clock.advance(by: date.timeIntervalSince(clock.now()))

        #expect(setup.viewModel.nextReminderLabel == nil)
    }

    struct DayCase: Sendable, CustomTestStringConvertible {
        let name: String
        let now: String
        let date: String
        let expected: String

        var testDescription: String { name }
    }

    nonisolated static let dayCases = [
        DayCase(name: "today", now: "2026-12-01 08:00", date: "2026-12-01 18:30", expected: "Today, 6:30 pm"),
        DayCase(name: "tomorrow", now: "2026-12-01 20:00", date: "2026-12-02 09:00", expected: "Tomorrow, 9:00 am"),
        DayCase(name: "3 days out", now: "2026-11-30 10:00", date: "2026-12-03 09:00",
                expected: "Thu Dec 3, 9:00 am"),
        // A 23-hour day: only 9.5 hours pass, and the calendar day still changes once.
        DayCase(name: "spring forward", now: "2026-03-07 23:30", date: "2026-03-08 09:00",
                expected: "Tomorrow, 9:00 am"),
        // A 25-hour day: 01:30 is the first, daylight-time 01:30.
        DayCase(name: "fall back", now: "2026-10-31 23:30", date: "2026-11-01 01:30",
                expected: "Tomorrow, 1:30 am"),
    ]

    @Test("The Next reminder text names the calendar day", arguments: dayCases)
    func nextReminderTextNamesTheDay(day: DayCase) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Self.laCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let now = try #require(formatter.date(from: day.now))
        let date = try #require(formatter.date(from: day.date))

        #expect(ContactDetailViewModel.nextReminderText(for: date, now: now, calendar: Self.laCalendar)
            == day.expected)
    }

    @Test("A zero-capacity override shows the badge and no Next reminder; a window with capacity shows none")
    func zeroCapacityContactShowsTheWindowBadge() async throws {
        var blocked = Case.trackedWithCadence.contact()
        blocked.reminderWindowOverride = Self.window(zeroCapacity: true)
        let zero = Self.scheduled(blocked)
        try await zero.scheduler.runFull()
        await zero.viewModel.load()

        #expect(zero.viewModel.showsWindowNeverOpens)
        #expect(zero.viewModel.nextReminderLabel == nil)

        let open = Self.scheduled(Case.trackedWithCadence.contact())
        try await open.scheduler.runFull()
        await open.viewModel.load()

        #expect(!open.viewModel.showsWindowNeverOpens)
        #expect(open.viewModel.nextReminderLabel != nil)
    }

    @Test("The badge clears after the override is fixed and the contact's run finishes")
    func windowBadgeClearsAfterTheOverrideIsFixed() async throws {
        var contact = Case.trackedWithCadence.contact()
        contact.reminderWindowOverride = Self.window(zeroCapacity: true)
        let setup = Self.scheduled(contact)
        try await setup.scheduler.runFull()
        await setup.viewModel.load()
        #expect(setup.viewModel.showsWindowNeverOpens)

        contact.reminderWindowOverride = nil
        try await setup.contacts.upsert(contact)
        try await setup.scheduler.run(for: contact.id)
        await setup.viewModel.load()

        #expect(!setup.viewModel.showsWindowNeverOpens)
        #expect(setup.viewModel.nextReminderLabel != nil)
    }

    /// Production occasions are empty until PR30, and a zero-capacity contact still gets occasion rows
    /// (§9 contract 4), so the badge names catch-up reminders and never claims there are none.
    @Test("The badge copy names catch-up reminders and never says no reminders")
    func windowBadgeCopyNeverSaysNoReminders() {
        let copy = ContactDetailViewModel.windowNeverOpensMessage.lowercased()

        #expect(!copy.contains("no reminders"))
        #expect(copy.contains("catch-up"))
    }
}

// An extension only to keep the struct body under `type_body_length`.
extension ContactDetailViewModelWindowGateTests {
    /// An open that counts as caught up moves the cadence slot, and the screen posts its announcement
    /// right after `openChannel` returns. `openChannel` reloads, so the Next reminder row shows the new
    /// cycle's slot while the screen stays open.
    @Test("A caught-up open moves the Next reminder row to the new cycle without leaving the screen")
    func caughtUpOpenMovesTheNextReminderRow() async throws {
        var contact = Case.trackedWithCadence.contact()
        contact.preferredChannel = .whatsapp
        contact.preferredChannelValue = "+14155550140"
        let setup = Self.scheduled(contact)
        try await setup.scheduler.runFull()
        await setup.viewModel.load()
        let before = try #require(setup.viewModel.nextReminderDate)
        let linker = RecordingDeepLinker()

        let alert = await setup.viewModel.openChannel(contactId: contact.id, using: linker.linker)

        #expect(alert == nil)
        #expect(ChannelAction.openedAnnouncement(channel: contact.preferredChannel, name: contact.displayName)
            != nil, "A caught-up channel announces the open.")
        let row = try await Self.cadenceRow(setup.reminders, contact)
        #expect(row.state == .pending)
        #expect(row.scheduledFor > before)
        #expect(setup.viewModel.nextReminderDate == row.scheduledFor)
        #expect(setup.viewModel.nextReminderLabel
            == ContactDetailViewModel.nextReminderText(for: row.scheduledFor, now: gateNow, calendar: Self.laCalendar))
    }
}
