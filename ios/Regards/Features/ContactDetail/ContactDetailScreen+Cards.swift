import SwiftUI

/// Contact Detail's card sections, split out of `ContactDetailScreen.swift`
/// when that file reached SwiftLint's 500-line `file_length` limit under
/// `--strict`. The split kept the views, labels, and identifiers unchanged,
/// which `ScreensAccessibilityTests` asserts exactly.
///
/// These call `detailRow` and `valueColor`, which is why the
/// sections extension in that file is no longer `private`; see the comment at
/// its declaration.
extension ContactDetailScreen {

    // MARK: - Cards

    func hero(contact: Contact) -> some View {
        VStack(spacing: 12) {
            Avatar(name: contact.displayName, size: 88,
                   hasAccentRing: contact.priorityTier == .innerCircle)
                .padding(.top, 16)
            Text(contact.displayName)
                .font(.system(.title, weight: .bold))
                .foregroundStyle(RegardsDS.ink)
                .accessibilityAddTraits(.isHeader)
            Text(viewModel.priorityLabel)
                .font(RegardsFont.serifItalic(.body))
                .foregroundStyle(RegardsDS.muted)
            // Static text, no control (TF-10, §10 item 4). Unmerge lives on
            // Merge Duplicates.
            if let merged = viewModel.mergedWithText {
                Text(merged)
                    .font(.footnote)
                    .foregroundStyle(RegardsDS.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("contact-detail.merged-with")
            }
        }
        .frame(maxWidth: .infinity)
    }

    func cadenceCard(contact: Contact) -> some View {
        VStack(spacing: 0) {
            SectionHeader("Cadence")
            RegardsCard {
                VStack(spacing: 0) {
                    detailRow(label: "Every", value: viewModel.cadenceLabel)
                    Hair(inset: 16)
                    detailRow(label: "Last talked", value: viewModel.lastTalkedLabel)
                    Hair(inset: 16)
                    detailRow(
                        label: "Status",
                        value: statusValue,
                        isDanger: viewModel.overdueSummary.isOverdue,
                        valueFocus: $isStatusFocused
                    )
                    // Same gate as Snooze: an ineligible contact (archived,
                    // untracked, no cadence, or a cadence under 1 day) never
                    // gets a cadence reminder, so a window means nothing.
                    if viewModel.canEditReminderWindow {
                        // Re-evaluated at the slot, when `nextReminderLabel`
                        // turns nil, so the row hides itself while the screen
                        // stays open.
                        if let date = viewModel.nextReminderDate {
                            TimelineView(.explicit([date])) { _ in
                                if let label = viewModel.nextReminderLabel {
                                    VStack(spacing: 0) {
                                        Hair(inset: 16)
                                        detailRow(label: "Next reminder", value: label)
                                    }
                                }
                            }
                        }
                        Hair(inset: 16)
                        reminderWindowRow(contact: contact)
                    }
                }
            }
        }
    }

    func reminderWindowRow(contact: Contact) -> some View {
        let value = contact.reminderWindowOverride == nil ? "Default window" : "Custom window"
        let change = Button {
            guard viewModel.allowsChange() else { return }
            windowEditor = makeWindowEditor(contact.id)
        } label: {
            HStack(spacing: 4) {
                lockGlyph
                Text("Change")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(RegardsDS.accentInk)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lockable("Change reminder window"))
        .accessibilityHint(viewModel.isLocked ? EntitlementStore.lockedHint : "")
        .accessibilityIdentifier("contact-detail.window-change")
        return VStack(alignment: .leading, spacing: 4) {
            AccessibilityAdaptiveLayout {
                HStack(spacing: 12) {
                    detailValue(label: "Reminder window", value: value, isAccent: false, isDanger: false)
                    Spacer()
                    change
                }
            } accessibility: {
                VStack(alignment: .leading, spacing: 8) {
                    detailValue(label: "Reminder window", value: value, isAccent: false, isDanger: false)
                    change
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Under both layouts, next to the Change button that fixes it
            // (§9 contract 2). VoiceOver reads the text; the glyph is decoration.
            if viewModel.showsWindowNeverOpens {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .accessibilityHidden(true)
                    Text(ContactDetailViewModel.windowNeverOpensMessage)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("contact-detail.window-never-opens")
                }
                .font(.footnote)
                .foregroundStyle(RegardsDS.danger)
                .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    func channelCard(contact: Contact) -> some View {
        VStack(spacing: 0) {
            SectionHeader("Preferred channel")
            RegardsCard {
                AccessibilityAdaptiveLayout {
                    HStack(spacing: 12) {
                        channelSummary(contact: contact)
                        Spacer()
                        channelChangeButton(contact: contact)
                    }
                } accessibility: {
                    VStack(alignment: .leading, spacing: 8) {
                        channelSummary(contact: contact)
                        channelChangeButton(contact: contact)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    func channelChangeButton(contact: Contact) -> some View {
        Button {
            guard viewModel.allowsChange() else { return }
            channelChoice = makeChannelChoice(contact)
        } label: {
            HStack(spacing: 4) {
                lockGlyph
                Text("Change")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(RegardsDS.accentInk)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lockable("Change preferred channel"))
        .accessibilityHint(viewModel.isLocked ? EntitlementStore.lockedHint : "")
        .accessibilityIdentifier("contact-detail.channel-change")
    }

    // MARK: - Soft lock (TF-14)

    /// A small lock in front of a write control's title while the trial has
    /// ended. VoiceOver skips it; the label says "Unlock to change." instead.
    @ViewBuilder
    var lockGlyph: some View {
        if viewModel.isLocked {
            Image(systemName: "lock.fill")
                .imageScale(.small)
                .accessibilityHidden(true)
        }
    }

    /// A write control's VoiceOver label, with "Unlock to change." while
    /// locked.
    func lockable(_ title: String) -> String {
        viewModel.isLocked ? EntitlementStore.lockedLabel(title) : title
    }

    func channelSummary(contact: Contact) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(RegardsDS.accentSoft)
                    .frame(width: 36, height: 36)
                ChannelGlyph(channel: contact.preferredChannel, size: 18, color: RegardsDS.accentInk)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.preferredChannel.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(RegardsDS.ink)
                Text(contact.preferredChannelValue)
                    .font(RegardsFont.mono(.footnote))
                    .foregroundStyle(RegardsDS.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.channelSummaryAccessibilityLabel(contact: contact))
        .accessibilityIdentifier("contact-detail.channel-summary")
    }

    var interactionsCard: some View {
        VStack(spacing: 0) {
            SectionHeader("Recent interactions")
            RegardsCard {
                if viewModel.interactions.isEmpty {
                    Text("No interactions logged yet.")
                        .font(.footnote)
                        .foregroundStyle(RegardsDS.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(viewModel.interactions.enumerated()), id: \.element.id) { idx, entry in
                            AccessibilityAdaptiveLayout {
                                HStack(alignment: .top, spacing: 12) {
                                    interactionDate(entry.dateLabel, fixedWidth: 64)
                                    interactionDescription(entry.descriptionLabel)
                                    Spacer()
                                }
                            } accessibility: {
                                VStack(alignment: .leading, spacing: 4) {
                                    interactionDate(entry.dateLabel)
                                    interactionDescription(entry.descriptionLabel)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(interactionAccessibilityLabel(entry))
                            .accessibilityIdentifier("contact-detail.interaction-row")
                            if idx < viewModel.interactions.count - 1 {
                                Hair(inset: 16)
                            }
                        }
                    }
                }
            }
        }
    }

    // The label is derived on `InteractionEntry` so it can be asserted in unit
    // tests without instantiating the view.
    func interactionAccessibilityLabel(
        _ entry: ContactDetailViewModel.InteractionEntry
    ) -> String {
        entry.accessibilityLabel
    }

    func notesCard(contact: Contact) -> some View {
        VStack(spacing: 0) {
            SectionHeader("Notes · private to Regards")
            RegardsCard {
                Text(contact.notes.isEmpty ? "No notes yet." : contact.notes)
                    .font(.subheadline)
                    .italic(!contact.notes.isEmpty)
                    .foregroundStyle(contact.notes.isEmpty ? RegardsDS.muted : RegardsDS.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .lineSpacing(3)
            }
        }
    }

    func interactionDate(_ value: String, fixedWidth: CGFloat? = nil) -> some View {
        Text(value)
            .font(RegardsFont.mono(.footnote))
            .foregroundStyle(RegardsDS.muted)
            .frame(width: fixedWidth, alignment: .leading)
    }

    func interactionDescription(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(RegardsDS.ink)
    }

    /// What VoiceOver hears after a Log other pick. nil when the pick failed
    /// because the app is locked: the paywall opened, and "Couldn't log"
    /// would report a fault that didn't happen. Not `private` so a test can
    /// check it.
    nonisolated static func logOtherAnnouncement(
        succeeded: Bool, isLocked: Bool, channel: Channel, name: String
    ) -> String? {
        if succeeded { return "Logged \(channel.displayName) with \(name)" }
        return isLocked ? nil : "Couldn't log \(channel.displayName) with \(name)."
    }
}
