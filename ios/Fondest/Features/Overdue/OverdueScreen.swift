import SwiftUI

public struct OverdueScreen: View {
    let viewModel: OverdueViewModel
    // View-local segment state + callback — same pattern as
    // `UpcomingScreen`. The tab root owns which actual `TabView` tab is
    // shown; this binding only drives the pill highlight and fires the
    // callback that asks the tab root to switch.
    @State private var segment: FondestSegment = .overdue
    // Wrapped in `@State` via `init` below, not a plain default-initialized
    // property — see `RowActionAnnouncer`'s doc comment for why.
    @State private var rowActionAnnouncer: RowActionAnnouncer
    @AccessibilityFocusState private var isSubtitleFocused: Bool
    // No default: a missed injection silently falling back to `.live` here
    // is exactly the class of bug that shipped unannounced/unfocused row
    // actions to device — every construction site must say which effects it
    // means, including production's own factory.
    var accessibilityEffects: RowActionAccessibilityEffects
    private let upcomingCount: Int
    private let onSwitchToUpcoming: () -> Void
    // Row tap opens the contact's channel (TF-08); a failure shows this
    // alert. See `OverdueRow.body`'s doc comment and `ARCHITECTURE.md` §10/R52.
    @State private var channelAlert: ChannelAlert?
    // Ignores a second tap while an open is in flight.
    @State private var isOpeningChannel = false
    @Environment(\.deepLinker) private var deepLinker

    public init(viewModel: OverdueViewModel,
                accessibilityEffects: RowActionAccessibilityEffects,
                upcomingCount: Int = 7,
                onSwitchToUpcoming: @escaping () -> Void = {},
                rowActionAnnouncer: RowActionAnnouncer) {
        self.viewModel = viewModel
        self.accessibilityEffects = accessibilityEffects
        self.upcomingCount = upcomingCount
        self.onSwitchToUpcoming = onSwitchToUpcoming
        self._rowActionAnnouncer = State(initialValue: rowActionAnnouncer)
    }

    // `List`, not `ScrollView` + `FondestCard` (owner decision, reversing
    // R52 before anything shipped — see `ARCHITECTURE.md`'s R52 register
    // entry): Caught up / Snooze move from per-row buttons to native swipe
    // actions, and `.swipeActions` only functions inside `List` — a custom
    // gesture would need `.accessibilityAction(named:)` wired and kept in
    // sync by hand forever, exactly the cost a real `List` avoids for free
    // via the VoiceOver rotor. The header content above the sectioned rows
    // (subtitle, segmented control, digest row) rides along as plain,
    // separator-hidden, clear-background rows so it reads the same as it
    // did outside a list — see each one's own modifiers below.
    public var body: some View {
        List {
            header
            listContent
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(FondestDS.background.ignoresSafeArea())
        // The old `ScrollView` carried a trailing `Color.clear.frame(height:
        // 40)` for this; `List` needs the same clearance explicitly (round
        // 12 follow-up) since the floating/minimizing tab bar doesn't
        // reserve its own footprint in `List`'s automatic bottom inset —
        // without this, the last row and the quiet-hours footer render
        // underneath it. Verified by screenshot at the bottom of the
        // scroll, not by reasoning about the number; see `ARCHITECTURE.md`
        // §10.
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 90)
        }
        .navigationTitle("Overdue")
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("screen.overdue")
        // No `.task { await viewModel.load() }` here — `FondestTabRoot`
        // loads both tab VMs concurrently on root appear so the cross-tab
        // counters are populated before the user sees either screen.
        // A Contact Detail Snooze arrives live through the
        // `observeSchedule()` subscription (TF-07f). `.onAppear` still
        // reloads on a tab switch back, which also re-subscribes if the
        // stream ended on a read error, and recomputes overdue days against
        // the current clock.
        .onAppear {
            Task { await viewModel.load() }
        }
        // A native `.alert`, not a custom sheet: see `channelAlert(_:)`.
        // `ios/docs/accessibility.md`'s "Known system-UI audit interruption"
        // covers the `.elementDetection` finding while it is open.
        .channelAlert($channelAlert)
    }

    private func openChannel(for row: OverdueRowState) {
        guard !isOpeningChannel else { return }
        isOpeningChannel = true
        Task {
            // Read before the open: a locked open logs nothing, so there is
            // nothing to announce.
            let wasLocked = viewModel.isLocked
            channelAlert = await viewModel.openChannel(contactId: row.contactId, using: deepLinker)
            isOpeningChannel = false
            if channelAlert == nil, !wasLocked,
               let message = ChannelAction.openedAnnouncement(channel: row.channel, name: row.name) {
                announceRowAction(message)
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(FondestDS.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityFocused($isSubtitleFocused)
            .plainListRow(topPadding: 4)

        FondestSegmentedControl(
            selection: Binding(
                get: { segment },
                set: { newValue in
                    segment = newValue
                    if newValue == .upcoming { onSwitchToUpcoming() }
                }
            ),
            options: [
                .init(id: .overdue, label: "Overdue", count: viewModel.overdueCount),
                .init(id: .upcoming, label: "Upcoming", count: upcomingCount)
            ]
        )
        .plainListRow(topPadding: 18)

        digestLead
            .plainListRow(topPadding: 8, bottomPadding: 16)
    }

    private var subtitle: String {
        guard viewModel.loadState == .loaded else {
            return viewModel.loadState == .loading ? "Loading…" : "Unavailable"
        }
        switch viewModel.overdueCount {
        case 0: return "all caught up"
        case 1: return "1 person"
        default: return "\(viewModel.overdueCount) people"
        }
    }

    @ViewBuilder
    private var listContent: some View {
        switch viewModel.loadState {
        case .loading:
            ProgressView("Loading overdue contacts")
                .frame(maxWidth: .infinity)
                .plainListRow(topPadding: 40)
        case .failed:
            loadError
                .plainListRow(topPadding: 32)
        case .loaded where viewModel.rows.isEmpty:
            emptyState
                .plainListRow(topPadding: 32)
        case .loaded:
            if !viewModel.innerCircleRows.isEmpty {
                rowSection(for: viewModel.innerCircleRows, header: "Inner circle · overdue", innerCircle: true)
            }
            if !viewModel.closeFriendRows.isEmpty {
                rowSection(for: viewModel.closeFriendRows, header: "Close friends · overdue")
            }
            if !viewModel.otherRows.isEmpty {
                rowSection(for: viewModel.otherRows, header: "Others · overdue")
            }
            // Re-evaluated at every listed slot, so the footer moves on or
            // hides itself each time a reminder fires while the screen stays open.
            let dates = viewModel.upcomingDigestDates
            if !dates.isEmpty {
                TimelineView(.explicit(dates)) { _ in
                    if let label = viewModel.nextDigestLabel {
                        Text("Next reminder: \(label)")
                            .font(.footnote)
                            .foregroundStyle(FondestDS.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("overdue.next-reminder")
                    }
                }
                .plainListRow(topPadding: 12)
            }
        }
    }

    private var digestLead: some View {
        Text("Send your regards")
            .font(FondestFont.serifItalic(.title2))
            .foregroundStyle(FondestDS.ink)
            .accessibilityIdentifier("overdue.digest-lead")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("All caught up", systemImage: "checkmark.circle")
                .foregroundStyle(FondestDS.ink)
        } description: {
            Text("Nobody's overdue right now.")
        }
        .frame(maxWidth: .infinity)
    }

    private var loadError: some View {
        ContentUnavailableView {
            Label("Unable to load overdue contacts", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Your contacts are still on this device. Try loading them again.")
        } actions: {
            Button("Try Again") {
                Task { await viewModel.load() }
            }
            .buttonStyle(.borderedProminent)
            .tint(FondestDS.accentInk)
        }
        .frame(maxWidth: .infinity)
    }

    /// One `Section` per priority tier. `SectionHeader` (the app's own
    /// uppercase-muted-caption primitive) is passed straight through as the
    /// `Section`'s header content rather than a plain `Text` — `.insetGrouped`
    /// would style a plain `Text` close to this already, but reusing the
    /// exact same primitive both screens already share keeps one definition
    /// of "what a section caption looks like," not two that could drift.
    @ViewBuilder
    private func rowSection(for rows: [OverdueRowState], header: String, innerCircle: Bool = false) -> some View {
        Section {
            ForEach(rows) { row in
                OverdueRow(
                    row: row,
                    isInnerCircle: innerCircle,
                    isLocked: viewModel.isLocked,
                    onTapContact: { openChannel(for: row) },
                    // Failure copy names only the action, never the
                    // contact's state (hosted review, post-#49 re-run): a
                    // failed Caught up can leave the contact snoozed (the
                    // catch path restores a snooze it had cleared) and a
                    // failed Snooze can mean the contact was archived
                    // mid-tap, so "Still overdue" was false on both. The
                    // reloaded list shows the true state; Upcoming and
                    // Contact Detail already phrase theirs this way.
                    // A locked tap opens the paywall and says nothing more.
                    onMarkCaughtUp: {
                        guard viewModel.allowsChange() else { return }
                        Task {
                            let succeeded = await viewModel.markCaughtUp(contactId: row.contactId)
                            if succeeded {
                                announceRowAction("Marked \(row.name) caught up")
                            } else {
                                announceRowAction("Couldn't mark \(row.name) caught up.")
                            }
                        }
                    },
                    onSnooze: {
                        guard viewModel.allowsChange() else { return }
                        Task {
                            let succeeded = await viewModel.snooze(contactId: row.contactId)
                            if succeeded {
                                announceRowAction("Snoozed \(row.name) 1 week")
                            } else {
                                announceRowAction("Couldn't snooze \(row.name).")
                            }
                        }
                    }
                )
                .listRowBackground(FondestDS.surface)
                .listRowSeparatorTint(FondestDS.hair)
            }
        } header: {
            SectionHeader(header)
                .listRowInsets(EdgeInsets())
        }
        .textCase(nil)
    }

    /// Announces a row action's outcome — success or failure, both call
    /// sites above use this — and lands focus on the subtitle (whose count
    /// reflects whichever actually happened by the time this fires) once the
    /// list has settled. The generation-guarded sequencing itself lives in
    /// `RowActionAnnouncer`, shared with `UpcomingScreen`. A failure with no
    /// announcement at all would leave a VoiceOver user believing a silently
    /// reverted optimistic removal succeeded.
    private func announceRowAction(_ message: String) {
        rowActionAnnouncer.fire(message, effects: accessibilityEffects) {
            isSubtitleFocused = true
        }
    }
}
