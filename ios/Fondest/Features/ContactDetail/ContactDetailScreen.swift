import SwiftUI

public struct ContactDetailScreen: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // Not `private`: the card builders live in
    // `ContactDetailScreen+Cards.swift`, split out at SwiftLint's 500-line
    // file limit, and `private` is file-scoped.
    @State var viewModel: ContactDetailViewModel
    // The Edit Contact form's model, built once when the user taps Edit and
    // kept here, so a reload of this screen never replaces it and loses
    // what the user typed.
    @State private var editor: EditContactViewModel?
    // Set at tap time so every push gets a fresh editor view model (the
    // same reason `contactDetail(for:)` builds a fresh screen model per push).
    // Not `private`: the Cadence card's Change button lives in `+Cards`.
    @State var windowEditor: ReminderWindowsViewModel?
    @State private var showsLogOtherChannelPicker = false
    // "Edit which card?" (TF-10); the picked card's editor opens once the sheet is gone.
    @State private var showsEditCardChoice = false
    @State private var pickedEditCardId: UUID?
    // A pick in the Log other or channel sheet after the trial ended while
    // the sheet was open. The paywall opens once the sheet is gone, because
    // the tab root can't present it over this screen's sheet.
    @State private var paywallOwed = false
    // Built at tap time, like `windowEditor`. Not `private`: the channel
    // card's Change button lives in `+Cards`.
    @State var channelChoice: ChannelChoiceViewModel?
    // Failure alert and in-flight guard for the Open button.
    @State private var channelAlert: ChannelAlert?
    @State private var isOpeningChannel = false
    @Environment(\.deepLinker) private var deepLinker
    // Wrapped in `@State` via `init` — see `RowActionAnnouncer`'s doc comment for why.
    @State private var rowActionAnnouncer: RowActionAnnouncer
    // Focus target for all three row actions: the Cadence card's "Status"
    // value, mirroring `OverdueScreen`/`UpcomingScreen`'s subtitle. Content
    // plausibly changed (overdue → on track), and it survives every reload
    // `load()` can take — the hero/cadence card vanishes only on a total
    // contact-fetch failure, which none of these writes can cause.
    // Not `private` — see `viewModel` above; the Cards file binds to it.
    @AccessibilityFocusState var isStatusFocused: Bool
    // No default: a missed injection silently falling back to `.live` is
    // exactly the class of bug that shipped unannounced/unfocused row
    // actions to device — every construction site must say which it means.
    var accessibilityEffects: RowActionAccessibilityEffects
    // No default, for the same reason: a screen built without it would show a
    // Change button that opens nothing.
    let makeWindowEditor: @MainActor (UUID) -> ReminderWindowsViewModel
    // No default, for the same reason as `makeWindowEditor`.
    let makeChannelChoice: @MainActor (Contact) -> ChannelChoiceViewModel
    // No default, for the same reason as `makeWindowEditor`.
    let makeEditor: @MainActor (Contact) -> EditContactViewModel

    public init(
        viewModel: ContactDetailViewModel,
        accessibilityEffects: RowActionAccessibilityEffects,
        rowActionAnnouncer: RowActionAnnouncer,
        makeWindowEditor: @escaping @MainActor (UUID) -> ReminderWindowsViewModel,
        makeChannelChoice: @escaping @MainActor (Contact) -> ChannelChoiceViewModel,
        makeEditor: @escaping @MainActor (Contact) -> EditContactViewModel
    ) {
        self._viewModel = State(initialValue: viewModel)
        self.accessibilityEffects = accessibilityEffects
        self.makeWindowEditor = makeWindowEditor
        self.makeChannelChoice = makeChannelChoice
        self.makeEditor = makeEditor
        self._rowActionAnnouncer = State(initialValue: rowActionAnnouncer)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let c = viewModel.contact {
                    hero(contact: c)
                    // In person has no app to open; Caught up and Log other stay.
                    if c.preferredChannel != .inPerson {
                        primaryCTA(contact: c)
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                    }
                    secondaryActions(contact: c)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)

                    cadenceCard(contact: c)
                    channelCard(contact: c)
                    interactionsCard
                    notesCard(contact: c)

                    Text("Notes stay on this device. Never written back to your address book.")
                        .font(.caption)
                        .foregroundStyle(RegardsDS.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 20)
                } else {
                    ProgressView().padding(.top, 100)
                }

                Color.clear.frame(height: 40)
            }
        }
        .background(RegardsDS.background.ignoresSafeArea())
        .scrollContentBackground(.hidden)
        .regardsContactTransitionDestination(id: viewModel.contactID)
        .accessibilityIdentifier("screen.contact-detail")
        .navigationTitle("Contact")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { editor != nil },
            set: { if !$0 { editor = nil } }
        )) {
            if let editor {
                EditContactScreen(viewModel: editor) {
                    await viewModel.load()
                    // Status doesn't change, so focus stays put.
                    announceRowAction("Saved to Contacts.", movesFocus: false)
                }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { windowEditor != nil },
            set: { if !$0 { windowEditor = nil } }
        )) {
            if let windowEditor {
                ReminderWindowsScreen(viewModel: windowEditor)
            }
        }
        // See `LogOtherChannelSheet`'s doc comment: a `.sheet` we build
        // ourselves, replacing an earlier `confirmationDialog` that rendered
        // as a popover with no reachable Cancel control.
        .sheet(isPresented: $showsLogOtherChannelPicker, onDismiss: presentOwedPaywall) {
            LogOtherChannelSheet(
                onSelect: { channel in
                    showsLogOtherChannelPicker = false
                    guard !viewModel.isLocked else {
                        paywallOwed = true
                        return
                    }
                    Task {
                        let succeeded = await viewModel.logOther(channel: channel)
                        // `viewModel.contact?.displayName`: this sheet is outside `if let c =
                        // viewModel.contact` below. `?? "this contact"` covers a failed reload too.
                        let name = viewModel.contact?.displayName ?? "this contact"
                        let message = Self.logOtherAnnouncement(
                            succeeded: succeeded, isLocked: viewModel.isLocked, channel: channel, name: name
                        )
                        if let message { announceRowAction(message) }
                    }
                },
                onCancel: { showsLogOtherChannelPicker = false }
            )
        }
        .sheet(isPresented: Binding(
            get: { channelChoice != nil },
            set: { if !$0 { channelChoice = nil } }
        ), onDismiss: presentOwedPaywall) {
            if let choice = channelChoice {
                ChannelChoiceSheet(
                    viewModel: choice,
                    onSelect: { option in
                        channelChoice = nil
                        guard !viewModel.isLocked else {
                            paywallOwed = true
                            return
                        }
                        Task {
                            let stored = await choice.choose(option)
                            await viewModel.load()
                            // A pick refused by the lock opened the paywall,
                            // so "Couldn't change" would be false.
                            guard stored != nil || !viewModel.isLocked else { return }
                            // Status doesn't change, so focus stays put.
                            announceRowAction(ChannelChoiceViewModel.announcement(for: stored), movesFocus: false)
                        }
                    },
                    onCancel: { channelChoice = nil }
                )
            }
        }
        .sheet(isPresented: $showsEditCardChoice, onDismiss: openPickedEditCard) {
            EditCardChoiceSheet(
                choices: viewModel.editChoices,
                onSelect: { pickedEditCardId = $0; showsEditCardChoice = false },
                onCancel: { showsEditCardChoice = false }
            )
        }
        .toolbar {
            if viewModel.contact != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if !viewModel.editChoices.isEmpty {
                            showsEditCardChoice = true
                        } else if let contact = viewModel.contact {
                            editor = makeEditor(contact)
                        }
                    } label: {
                        Text("Edit")
                            .foregroundStyle(RegardsDS.accentInk)
                    }
                    .accessibilityIdentifier("contact-detail.edit")
                }
            }
        }
        .channelAlert($channelAlert)
        .task { await viewModel.load() }
    }
}

extension ContactDetailScreen {
    // Not `private`: `ContactAccessibilityTests` (another file) calls this
    // directly, and a `private extension` isn't visible outside its file.
    static func channelSummaryAccessibilityLabel(contact: Contact) -> String {
        ContactValueAccessibility.label(
            contact.preferredChannel.displayName,
            displayedValue: contact.preferredChannelValue,
            channel: contact.preferredChannel,
            annotation: "preferred"
        )
    }

    /// What VoiceOver hears after the Open button. nil when the open showed
    /// an alert, since the alert says what happened, nil for a channel
    /// that records nothing on open, and nil while locked (TF-14), when the
    /// open logs nothing. Not `private` so a test can check the guard the
    /// button runs.
    static func openAnnouncement(alert: ChannelAlert?, contact: Contact, isLocked: Bool = false) -> String? {
        guard alert == nil, !isLocked else { return nil }
        return ChannelAction.openedAnnouncement(channel: contact.preferredChannel, name: contact.displayName)
    }

    /// Pushes the editor for the card picked in "Edit which card?".
    private func openPickedEditCard() {
        guard let id = pickedEditCardId else { return }
        pickedEditCardId = nil
        if let card = viewModel.cards.first(where: { $0.id == id }) { editor = makeEditor(card) }
    }

    /// Opens the paywall that a locked sheet pick owes, once the sheet is gone.
    private func presentOwedPaywall() {
        guard paywallOwed else { return }
        paywallOwed = false
        _ = viewModel.allowsChange() // Opens the paywall while still locked.
    }
}

// `internal`, not `private`: the card builders moved to
// `ContactDetailScreen+Cards.swift` at SwiftLint's 500-line file limit and
// call `detailRow` and `valueColor` from there. `private` is
// file-scoped, so keeping it would mean either duplicating those helpers or
// threading them through as parameters.
extension ContactDetailScreen {

    // MARK: - Sections
    // Moved out of the struct body for SwiftLint's type_body_length — a
    // `private extension` in the same file has the same visibility as a
    // `private` struct member, so this is a pure move.

    func primaryCTA(contact: Contact) -> some View {
        Button {
            guard !isOpeningChannel else { return }
            isOpeningChannel = true
            Task {
                let wasLocked = viewModel.isLocked
                channelAlert = await viewModel.openChannel(contactId: contact.id, using: deepLinker)
                isOpeningChannel = false
                if let message = Self.openAnnouncement(alert: channelAlert, contact: contact, isLocked: wasLocked) {
                    announceRowAction(message)
                }
            }
        } label: {
            HStack(spacing: 10) {
                ChannelGlyph(channel: contact.preferredChannel, size: 20, color: RegardsDS.background)
                Text("Open \(contact.preferredChannel.displayName)")
                    .font(.headline)
                    .foregroundStyle(RegardsDS.background)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 54)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
            .background(RegardsDS.accentInk, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(contact.preferredChannel.displayName)")
        .accessibilityHint(openHint(contact: contact))
        .accessibilityIdentifier("contact-detail.open-channel")
    }

    func secondaryActions(contact: Contact) -> some View {
        AccessibilityAdaptiveLayout {
            HStack(spacing: 8) {
                secondaryItems(contact: contact)
            }
        } accessibility: {
            VStack(spacing: 8) {
                secondaryItems(contact: contact)
            }
        }
    }

    func openHint(contact: Contact) -> String {
        guard contact.preferredChannel.recordsOnOpen else { return "Then mark them caught up." }
        return viewModel.isLocked ? "Unlock to count it as caught up." : "Counts as caught up."
    }

    // Each action asks `allowsChange()` first. While locked it opens the
    // paywall, so nothing is written or announced and no sheet opens.
    @ViewBuilder
    func secondaryItems(contact: Contact) -> some View {
        secondaryAction(
            "Caught up", identifier: "contact-detail.caught-up", hint: "Logs an interaction now and updates status."
        ) {
            guard viewModel.allowsChange() else { return }
            Task {
                let succeeded = await viewModel.markCaughtUp()
                if succeeded {
                    announceRowAction("Marked \(contact.displayName) caught up")
                } else {
                    announceRowAction("Couldn't mark \(contact.displayName) caught up.")
                }
            }
        }
        // `SchedulingPass.snooze` refuses anyone else, so the button would
        // only ever fail for them.
        if contact.isCadenceEligible {
            // No name in the label, unlike Overdue's "Snooze <name> 1 week":
            // the name distinguishes rows there, while this screen is about
            // one contact and its siblings are plain "Caught up"/"Log other".
            secondaryAction(
                "Snooze 1 week", identifier: "contact-detail.snooze", hint: "Pushes the next reminder out one week."
            ) {
                guard viewModel.allowsChange() else { return }
                Task {
                    let succeeded = await viewModel.snooze()
                    // Success moves focus like every other action here,
                    // because R56 made Status genuinely change on success.
                    // Failure passes `false` — nothing changed to read.
                    if succeeded {
                        announceRowAction("Snoozed \(contact.displayName) 1 week")
                    } else {
                        announceRowAction("Couldn't snooze \(contact.displayName).", movesFocus: false)
                    }
                }
            }
        }
        secondaryAction(
            "Log other", identifier: "contact-detail.log-other", hint: "Choose the channel you used to reach them."
        ) {
            guard viewModel.allowsChange() else { return }
            showsLogOtherChannelPicker = true
        }
    }

    /// Announces a row action's outcome — success or failure, every call
    /// site above and the Log-other channel buttons below use this — and,
    /// when `movesFocus`, lands focus on the Cadence card's "Status" value;
    /// sequencing lives in `RowActionAnnouncer`, shared with
    /// `OverdueScreen`/`UpcomingScreen`.
    /// `private` (staged review round 8, nit) — every call site is inside
    /// this file, matching `OverdueScreen`/`UpcomingScreen`'s own
    /// `announceRowAction`; this one had drifted non-private with no caller
    /// outside this file to justify it, the one gap in an otherwise
    /// consistent trio that carries contact-name-bearing announcement text.
    ///
    /// `movesFocus` defaults to `true` — focus moves to Status whenever
    /// Status has genuinely changed by the time it lands there. That covers
    /// Caught up and Log other, both of which move
    /// `Contact.lastInteractedAt`, and now Snooze's *success* branch too.
    ///
    /// Snooze's success branch used to pass `false` as well (staged review
    /// round 9), on the reasoning that Snooze never touches
    /// `lastInteractedAt` (decision #31) and this screen had no reminder
    /// read of its own, leaving `overdueSummary` — the value Status reads —
    /// byte-identical either way; focus would land on an unchanged "N days
    /// overdue" and VoiceOver would read it straight after the announcement
    /// as if it were new. **R56 invalidated that in this same PR** (staged
    /// review round 11): `ContactDetailViewModel.load()` now reads
    /// `scheduler.pendingSnoozeDate(contactId:)`, `overdueSummary`
    /// suppresses overdue state while a pending snooze is still in the
    /// future, and `snooze()` reloads on success — so the success branch is
    /// now the one branch that *does* change the focus target's text,
    /// colour and danger state (`overdueSummaryClearsAfterSuccessfulSnooze`
    /// proves it). Keeping `false` there would have meant the only action
    /// that changes Status is the only one that refuses to announce it by
    /// focus. Caught by staged review round 13.
    ///
    /// The failure branch still passes `false` explicitly, and for the
    /// original reason, which failure never invalidated: nothing was
    /// written, so Status is byte-identical and the announcement is the one
    /// true thing to say.
    private func announceRowAction(_ message: String, movesFocus: Bool = true) {
        rowActionAnnouncer.fire(message, effects: accessibilityEffects) {
            if movesFocus {
                isStatusFocused = true
            }
        }
    }

    // MARK: - Helpers

    /// While locked, the button shows a lock and says "Unlock to change."
    func secondaryAction(
        _ title: String, identifier: String, hint: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                lockGlyph
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(RegardsDS.accentInk)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
            .background(RegardsDS.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(RegardsDS.hair, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lockable(title))
        .accessibilityHint(viewModel.isLocked ? EntitlementStore.lockedHint : hint)
        .accessibilityIdentifier(identifier)
    }

    func detailRow(label: String,
                   value: String,
                   isAccent: Bool = false,
                   isDanger: Bool = false,
                   valueFocus: AccessibilityFocusState<Bool>.Binding? = nil) -> some View {
        detailValue(label: label, value: value, isAccent: isAccent, isDanger: isDanger, valueFocus: valueFocus)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
    }

    func detailValue(label: String,
                     value: String,
                     isAccent: Bool,
                     isDanger: Bool,
                     valueFocus: AccessibilityFocusState<Bool>.Binding? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.caption2)
                .kerning(0.5)
                .foregroundStyle(RegardsDS.muted)
            Text(value)
                .font(.body.weight(isAccent ? .semibold : .medium))
                .foregroundStyle(valueColor(isAccent: isAccent, isDanger: isDanger))
                .accessibilityIdentifier(
                    "contact-detail.detail-value-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))"
                )
                // Optional, not unconditional: only the "Status" row (the
                // one call site that passes `valueFocus`) is this screen's
                // row-action focus target — see `ContactDetailScreen`'s
                // `isStatusFocused` doc comment for why that row specifically.
                .modifier(OptionalAccessibilityFocus(focus: valueFocus))
        }
    }

    func valueColor(isAccent: Bool, isDanger: Bool) -> Color {
        if isDanger { return RegardsDS.danger }
        if isAccent { return RegardsDS.accentInk }
        return RegardsDS.ink
    }

    var statusValue: String {
        let (days, overdue) = viewModel.overdueSummary
        guard overdue else { return "on track" }
        // Singular "1 day overdue" (nit, staged review round 9's own
        // review, fixed round 10): newly reachable for a never-contacted
        // contact exactly 1 day past its cadence, since decision #29's
        // `?? createdAt` anchor (R8) made `days == 1` a real value here for
        // the first time — same `N == 1 ? singular : plural` pattern as
        // `Contact.relativeDescription`'s week/month/year branches.
        return days == 1 ? "1 day overdue" : "\(days) days overdue"
    }
}

/// `.accessibilityFocused(_:)` takes a concrete, non-optional
/// `AccessibilityFocusState<Bool>.Binding` — this lets `detailValue` accept
/// one only for the single call site (Contact Detail's "Status" row) that
/// needs to be a row-action focus target, without every other `detailRow`
/// call threading through a throwaway binding of its own.
private struct OptionalAccessibilityFocus: ViewModifier {
    let focus: AccessibilityFocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let focus {
            content.accessibilityFocused(focus)
        } else {
            content
        }
    }
}
