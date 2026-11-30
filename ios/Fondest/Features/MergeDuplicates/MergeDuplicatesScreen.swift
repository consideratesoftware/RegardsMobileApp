import SwiftUI

/// Merge Duplicates (ARCHITECTURE.md §10 item 6, TF-10): the Merged section
/// with Unmerge, the suggestion cards with the primary picker, Merge and
/// Skip, and Link two contacts. While locked each of them opens the paywall
/// and writes nothing.
public struct MergeDuplicatesScreen: View {
    let viewModel: MergeDuplicatesViewModel

    public init(viewModel: MergeDuplicatesViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        @Bindable var bindable = viewModel
        ScrollView {
            VStack(spacing: 0) {
                header

                summaryRule
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 18)

                content

                Color.clear.frame(height: 40)
            }
        }
        .background(RegardsDS.background.ignoresSafeArea())
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("screen.merge-duplicates")
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.load() }
        // The link result is spoken once the sheet is gone and focus has
        // moved back here, so the focus change can't flush it.
        .sheet(isPresented: $bindable.isLinkSheetPresented, onDismiss: announceLinkResult) {
            LinkContactsSheet(viewModel: viewModel)
        }
        .alert(
            viewModel.alertMessage ?? "",
            isPresented: Binding(
                get: { viewModel.alertMessage != nil },
                set: { if !$0 { viewModel.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Find duplicates")
                .font(.system(.largeTitle, weight: .bold))
                .foregroundStyle(RegardsDS.ink)
                .accessibilityAddTraits(.isHeader)
            Text("Group two entries under one reminder. Nothing is merged in your address book — only in Regards.")
                .font(.subheadline)
                .foregroundStyle(RegardsDS.muted)
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var summaryRule: some View {
        HStack(spacing: 14) {
            Text(summaryLabel)
                .font(RegardsFont.mono(.caption))
                .foregroundStyle(RegardsDS.muted)
            Hair().frame(maxWidth: .infinity)
            Text("ranked by strength")
                .font(RegardsFont.mono(.caption))
                .foregroundStyle(RegardsDS.muted)
        }
    }

    private var summaryLabel: String {
        switch viewModel.loadState {
        case .loading:
            "Checking contacts"
        case .failed:
            "Check unavailable"
        case .loaded:
            "\(viewModel.candidates.count) candidate\(viewModel.candidates.count == 1 ? "" : "s")"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.loadState {
        case .loading:
            ProgressView("Checking contacts")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        case .failed:
            loadError
        case .loaded:
            if !viewModel.merged.isEmpty { mergedSection }
            if viewModel.candidates.isEmpty {
                empty
            } else {
                ForEach(viewModel.candidates) { candidate in
                    CandidateCard(
                        state: candidate,
                        isLocked: viewModel.isLocked,
                        isSaving: viewModel.isSaving,
                        onTapPrimary: { isA in
                            viewModel.setPrimary(for: candidate.id, isA: isA)
                        },
                        onTapMerge: { merge(candidate) },
                        onTapSkip: { skip(candidate) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            linkButton
        }
    }

    // MARK: - Merged

    private var mergedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Merged")
                .font(.headline)
                .foregroundStyle(RegardsDS.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(viewModel.merged) { group in
                mergedRow(group)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
    }

    private func mergedRow(_ group: MergedGroupState) -> some View {
        let names = MergeDuplicatesViewModel.namesText(group.names)
        let title = "Unmerge \(names)"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(names)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RegardsDS.ink)
                if let primary = group.names.first {
                    Text("Primary: \(primary)")
                        .font(.footnote)
                        .foregroundStyle(RegardsDS.muted)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("merge-duplicates.group")
            Spacer(minLength: 8)
            Button {
                Task {
                    if await viewModel.unmerge(groupId: group.id) { announce("Unmerged \(names)") }
                }
            } label: {
                Text("Unmerge")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RegardsDS.accentInk)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isSaving)
            .accessibilityLabel(viewModel.isLocked ? EntitlementStore.lockedLabel(title) : title)
            .accessibilityHint(
                viewModel.isLocked ? EntitlementStore.lockedHint : "Each card gets its own reminders again."
            )
            .accessibilityIdentifier("merge-duplicates.unmerge")
        }
        .padding(14)
        .background(RegardsDS.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Actions

    private func merge(_ candidate: DuplicateCandidateState) {
        let names = MergeDuplicatesViewModel.namesText([candidate.a.displayName, candidate.b.displayName])
        Task {
            if await viewModel.merge(candidateId: candidate.id) { announce("Merged \(names)") }
        }
    }

    private func skip(_ candidate: DuplicateCandidateState) {
        let names = MergeDuplicatesViewModel.namesText([candidate.a.displayName, candidate.b.displayName])
        Task {
            if await viewModel.skip(candidateId: candidate.id) { announce("Skipped \(names)") }
        }
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private func announceLinkResult() {
        Task {
            await RowActionAccessibilityEffects.settleRunLoop()
            viewModel.announcePendingLink()
        }
    }

    private var linkButton: some View {
        let title = "Link two contacts"
        return Button {
            viewModel.openLinkSheet()
        } label: {
            Label(title, systemImage: "link")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RegardsDS.accentInk)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isSaving)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .accessibilityLabel(viewModel.isLocked ? EntitlementStore.lockedLabel(title) : title)
        .accessibilityHint(viewModel.isLocked ? EntitlementStore.lockedHint : "Pick 2 cards to merge.")
        .accessibilityIdentifier("merge-duplicates.link")
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text("No duplicates found.")
                .font(RegardsFont.serifItalic(.title))
                .foregroundStyle(RegardsDS.ink)
            Text("Regards didn't find any contacts that look like duplicates.")
                .font(.subheadline)
                .foregroundStyle(RegardsDS.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 16)
    }

    private var loadError: some View {
        ContentUnavailableView {
            Label("Unable to check for duplicates", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Your contacts are still on this device. Try checking them again.")
        } actions: {
            Button("Try Again") {
                Task { await viewModel.load() }
            }
            .buttonStyle(.borderedProminent)
            .tint(RegardsDS.accentInk)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 32)
    }
}

struct CandidateCard: View {
    let state: DuplicateCandidateState
    let isLocked: Bool
    let isSaving: Bool
    let onTapPrimary: (Bool) -> Void
    let onTapMerge: () -> Void
    let onTapSkip: () -> Void

    private var names: String {
        MergeDuplicatesViewModel.namesText([state.a.displayName, state.b.displayName])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RegardsTag(tagText, tone: state.confidence == .high && !state.isPicked ? .accent : .neutral)
                if !state.isPicked {
                    Text(state.rationale)
                        .font(RegardsFont.mono(.caption))
                        .foregroundStyle(RegardsDS.muted)
                }
                Spacer()
                Button(action: onTapSkip) {
                    Text("Skip")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(RegardsDS.accentInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
                .accessibilityLabel(isLocked ? EntitlementStore.lockedLabel("Skip \(names)") : "Skip \(names)")
                .accessibilityHint(
                    isLocked ? EntitlementStore.lockedHint : "Hides this suggestion. It won't come back."
                )
                .accessibilityIdentifier("merge-duplicates.skip")
            }

            HStack(spacing: 10) {
                candidateTile(
                    state.a,
                    isPrimary: state.keptFace == nil && state.primaryIsA,
                    identifier: "merge-duplicates.primary-a",
                    onTap: { onTapPrimary(true) }
                )
                candidateTile(
                    state.b,
                    isPrimary: state.keptFace == nil && !state.primaryIsA,
                    identifier: "merge-duplicates.primary-b",
                    onTap: { onTapPrimary(false) }
                )
            }

            if let face = state.keptFace {
                Text("Joins \(face.displayName)'s group. \(face.displayName) stays primary unless you pick a card.")
                    .font(.footnote)
                    .foregroundStyle(RegardsDS.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("merge-duplicates.kept-face")
            }

            Button(action: onTapMerge) {
                Text("Merge virtually")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        // `accentInk` so the white headline passes AA body contrast.
                        RegardsDS.accentInk,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isSaving)
            .accessibilityLabel(isLocked ? EntitlementStore.lockedLabel("Merge \(names)") : "Merge \(names)")
            .accessibilityHint(
                isLocked ? EntitlementStore.lockedHint : "Virtual merge only. Your address book isn't changed."
            )
            .accessibilityIdentifier("merge-duplicates.merge")
        }
        .padding(14)
        .background(RegardsDS.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(RegardsDS.hair, lineWidth: 0.5)
        )
    }

    private var tagText: String {
        if state.isPicked { return MergeDuplicatesViewModel.pickedRationale }
        switch state.confidence {
        case .high: return "high match"
        case .medium: return "probable match"
        case .low: return "name only"
        }
    }

    private func candidateTile(_ member: DuplicateCandidateState.Member,
                               isPrimary: Bool,
                               identifier: String,
                               onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Avatar(name: member.displayName, size: 36)
                    if isPrimary {
                        Text("PRIMARY")
                            .font(.caption2.weight(.bold))
                            .kerning(0.5)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(RegardsDS.accentInk))
                            .offset(x: 10, y: -6)
                    }
                }
                Text(member.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RegardsDS.ink)
                    .lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    if let phone = member.phone {
                        Text(phone).font(RegardsFont.mono(.caption))
                    }
                    if let email = member.email {
                        Text(email).font(RegardsFont.mono(.caption))
                    }
                    Text(member.cadenceText).font(.caption)
                }
                .foregroundStyle(RegardsDS.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RegardsDS.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isPrimary ? RegardsDS.accent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        // `.accessibilityRepresentation`, as on `OverdueRow` (R52): with only
        // `.accessibilityLabel`, the tile leaked 5 child elements (avatar,
        // name, handles, cadence). A `Button` representation keeps the
        // button trait and leaves 0 children.
        .accessibilityRepresentation {
            Button(action: onTap) {
                Text(Self.memberLabel(member, isPrimary: isPrimary))
            }
            .disabled(isSaving)
        }
        .accessibilityIdentifier(identifier)
        .accessibilityHint(isPrimary ? "Currently set as primary." : "Double-tap to make primary.")
    }

    /// The spoken label: name, phone, email, cadence, then "primary" on the
    /// primary tile. The link sheet's rows use it with `isPrimary` false.
    static func memberLabel(_ member: DuplicateCandidateState.Member, isPrimary: Bool) -> String {
        var parts = [member.displayName]
        if let phone = member.phone {
            parts.append(ContactValueAccessibility.label(
                "Phone",
                displayedValue: phone,
                speech: .verbatim
            ))
        }
        if let email = member.email {
            parts.append(ContactValueAccessibility.label(
                "Email",
                displayedValue: email,
                speech: .email
            ))
        }
        parts.append(member.cadenceText)
        if isPrimary {
            parts.append("primary")
        }
        return parts.joined(separator: ", ")
    }
}
