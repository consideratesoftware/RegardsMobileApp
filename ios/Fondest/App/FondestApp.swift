import Foundation
import SwiftUI

@main @MainActor
struct FondestApp: App {
    @State private var launch: AppLaunchCoordinator

    init() {
        let launch = AppLaunchCoordinator.configuredForCurrentProcess()
        launch.attach(billing: BillingConfiguration.forCurrentProcess())
        _launch = State(initialValue: launch)
        // Before launch finishes: an action that launched the app is
        // delivered to the adapter's delegate, so the delegate must be set.
        UserNotificationsAdapter.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView(launch: launch)
                .modifier(UITestDynamicTypeOverride())
        }
    }
}

/// The first SwiftUI view the user sees. The splash remains visible until the
/// persisted runtime has loaded, then the profile decides whether onboarding
/// or the tab root is next.
struct RootView: View {
    @State var launch: AppLaunchCoordinator
    @State private var showsTransparency = false
    @State private var launchFailureEffectGeneration = 0
    /// Latch for the scenePhase gate below. Foregrounding always routes
    /// `.background → .inactive → .active`, so `oldPhase` at `.active` is
    /// always `.inactive`, never `.background` — this remembers "passed
    /// through `.background`" across that hop instead. A same-foreground
    /// blip (`.active → .inactive → .active`, e.g. Control Center) never
    /// sets it.
    @State private var pendingForegroundReconcile = false
    @AccessibilityFocusState private var launchFailureFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var launchFailureAccessibilityEffects = LaunchFailureAccessibilityEffects.live

    var body: some View {
        ZStack {
            switch launch.phase {
            case .loading:
                SplashView()
                    .transition(.opacity)
            case .onboarding:
                OnboardingFlowView(launch: launch, onWhyWeAsk: { showsTransparency = true })
            case .ready:
                if let runtime = launch.runtime {
                    FondestTabRoot(
                        runtime: runtime,
                        reconciliationGeneration: launch.reconciliationCount,
                        notifications: launch.notifications,
                        contactsAccess: launch.makeContactsAccessViewModel(),
                        calendarAccess: launch.makeCalendarAccessViewModel(),
                        waitForReconciliation: { await launch.waitForReconciliation() },
                        entitlement: launch.entitlement,
                        dataControls: launch.makeDataControlsViewModel()
                    )
                    .transition(.opacity)
                } else {
                    launchFailure
                        .transition(.opacity)
                }
            case .failed:
                launchFailure
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: launch.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: launch.onboardingStep)
        .task {
            await launch.start()
        }
        // Re-reconcile Contacts every foreground (ARCHITECTURE.md §7);
        // launch itself already covers the first appearance. `.active`
        // reached without the latch set is a same-foreground blip; plain
        // `.inactive` is just the hop the latch survives.
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                pendingForegroundReconcile = true
            case .active where pendingForegroundReconcile:
                pendingForegroundReconcile = false
                Task { await launch.handleSceneActivation() }
            default:
                break
            }
        }
        .onChange(of: launchFailureMessage, initial: true) { _, message in
            launchFailureEffectGeneration &+= 1
            let effectGeneration = launchFailureEffectGeneration
            guard let message else {
                launchFailureFocused = false
                return
            }
            let effects = launchFailureAccessibilityEffects
            Task { @MainActor in
                await effects.yieldControl()
                guard launchFailureEffectGeneration == effectGeneration else { return }
                effects.announce(message)
                await effects.yieldControl()
                guard launchFailureEffectGeneration == effectGeneration else { return }
                launchFailureFocused = true
                effects.didFocusRetry()
            }
        }
        .sheet(isPresented: $showsTransparency) {
            NavigationStack {
                TransparencyScreen()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsTransparency = false }
                        }
                    }
            }
        }
    }

    private var launchFailure: some View {
        ContentUnavailableView {
            Label("Unable to open Fondest", systemImage: "exclamationmark.triangle")
        } description: {
            Text(launch.statusMessage ?? "Fondest couldn't open its local data. Try again.")
        } actions: {
            Button {
                Task { await launch.retry() }
            } label: {
                Text("Try Again")
                    .font(.headline)
                    .foregroundStyle(FondestDS.background)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .background(FondestDS.accentInk, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityFocused($launchFailureFocused)
            .accessibilityIdentifier("launch.try-again")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FondestDS.background.ignoresSafeArea())
        .accessibilityIdentifier("launch.failure")
    }

    private var launchFailureMessage: String? {
        guard launch.phase == .failed || (launch.phase == .ready && launch.runtime == nil) else {
            return nil
        }
        return launch.statusMessage ?? "Fondest couldn't open its local data. Try again."
    }
}

/// The tab-bar root. Every feature screen reaches users through one of the
/// four tabs. Each tab wraps its content in a `NavigationStack` so pushes
/// (Contact Detail, Edit, Transparency, …) stay local to the tab.
struct FondestTabRoot: View {
    let runtime: AppRuntime
    /// Threaded straight through from `AppLaunchCoordinator.reconciliationCount`
    /// via `RootView` — see `AllContactsScreen.reconciliationGeneration`'s
    /// doc comment for why this exists instead of a `scenePhase` hook.
    let reconciliationGeneration: Int
    @State private var navigation = FondestNavigationState()
    @State private var overdueVM: OverdueViewModel
    @State private var upcomingVM: UpcomingViewModel
    @State private var mergeDuplicatesVM: MergeDuplicatesViewModel
    /// Nil when the launch has no notification seam, which hides the Settings
    /// notifications section.
    @State var notificationPermissionVM: NotificationPermissionViewModel?
    /// Nil when the launch has no Contacts (or Calendar) source, which hides
    /// that Settings row.
    @State var contactsAccessVM: ContactsAccessViewModel?
    @State var calendarAccessVM: CalendarAccessViewModel?
    @State var defaultChannelVM: DefaultChannelViewModel
    /// Nil when the launch has no billing, which hides the purchase cards.
    /// `AppLaunchCoordinator` owns it (+Entitlement).
    @State var entitlement: EntitlementStore?
    /// Nil when the launch has no data repository, which hides Your data.
    @State var dataControlsVM: DataControlsViewModel?
    @State private var intentRouter = FondestIntentRouter.shared
    @Namespace private var overdueContactTransition
    @Namespace private var upcomingContactTransition
    @Namespace private var contactsContactTransition

    init(
        runtime: AppRuntime,
        reconciliationGeneration: Int = 0,
        notifications: (any NotificationScheduling)? = nil,
        contactsAccess: ContactsAccessViewModel? = nil,
        calendarAccess: CalendarAccessViewModel? = nil,
        waitForReconciliation: @escaping @MainActor () async -> Bool = { false },
        entitlement: EntitlementStore? = nil,
        dataControls: DataControlsViewModel? = nil
    ) {
        self.runtime = runtime
        self.reconciliationGeneration = reconciliationGeneration
        self._overdueVM = State(
            initialValue: Self.makeOverdueViewModel(runtime: runtime, entitlement: entitlement)
        )
        self._upcomingVM = State(
            initialValue: Self.makeUpcomingViewModel(runtime: runtime, entitlement: entitlement)
        )
        self._mergeDuplicatesVM = State(
            initialValue: Self.makeMergeDuplicatesViewModel(runtime: runtime, entitlement: entitlement)
        )
        self._notificationPermissionVM = State(
            initialValue: notifications.map { NotificationPermissionViewModel(notifications: $0) }
        )
        self._contactsAccessVM = State(initialValue: contactsAccess)
        self._calendarAccessVM = State(initialValue: calendarAccess)
        self._defaultChannelVM = State(
            initialValue: Self.makeDefaultChannelViewModel(
                runtime: runtime, waitForReconciliation: waitForReconciliation, entitlement: entitlement
            )
        )
        self._entitlement = State(initialValue: entitlement)
        self._dataControlsVM = State(initialValue: dataControls)
    }

    // MARK: - View model composition
    //
    // These factories each have one production call site, below the repo's
    // three-call-site bar for extracting a helper. They stay anyway, and the
    // justification is specific rather than stylistic: composition is the
    // thing being tested. `AppRuntimeTests` calls every one of them to prove
    // the production runtime injects the persisted window (R9a), shares one
    // clock across screens, and never retains mock timing — assertions that
    // are impossible to make against a view model constructed inline inside a
    // `State` initializer, because no test can reach it. Inlining these would
    // trade a named seam for silently untested composition, which is how R9
    // survived as long as it did. Each factory is also the single place a new
    // dependency has to be threaded, so a missed injection fails in one
    // place instead of two.

    @MainActor
    static func makeOverdueViewModel(runtime: AppRuntime, entitlement: EntitlementStore? = nil) -> OverdueViewModel {
        OverdueViewModel(
            contacts: runtime.environment.contacts,
            reminders: runtime.environment.reminders,
            scheduler: runtime.scheduler,
            clock: runtime.clock,
            calendar: runtime.userCalendar,
            entitlement: entitlement
        )
    }

    @MainActor
    static func makeUpcomingViewModel(runtime: AppRuntime, entitlement: EntitlementStore? = nil) -> UpcomingViewModel {
        UpcomingViewModel(
            contacts: runtime.environment.contacts,
            reminders: runtime.environment.reminders,
            scheduler: runtime.scheduler,
            window: runtime.window,
            clock: runtime.clock,
            entitlement: entitlement
        )
    }

    @MainActor
    static func makeAllContactsViewModel(runtime: AppRuntime) -> AllContactsViewModel {
        AllContactsViewModel(
            contacts: runtime.environment.contacts,
            clock: runtime.clock
        )
    }

    @MainActor
    static func makeContactDetailViewModel(
        contactId: UUID,
        runtime: AppRuntime,
        entitlement: EntitlementStore? = nil
    ) -> ContactDetailViewModel {
        ContactDetailViewModel(
            contactId: contactId,
            contacts: runtime.environment.contacts,
            interactionsRepo: runtime.environment.interactions,
            scheduler: runtime.scheduler,
            clock: runtime.clock,
            calendar: runtime.userCalendar,
            entitlement: entitlement
        )
    }

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                modernTabView
            } else {
                legacyTabView
            }
        }
        .modifier(FondestTabBarBehavior())
        // `accentInk` (darker warm) rather than `accent` (lighter terracotta)
        // so tab-bar icon + label contrast passes AA against the tab bar's
        // translucent system surface — `accent` on that surface measures
        // ~3.4:1, below body-text AA. `accentInk` is ~8:1.
        .tint(FondestDS.accentInk)
        .onChange(of: intentRouter.request) { _, request in
            handleIntentRequest(request)
        }
        // Kick off both VMs up-front so the cross-tab counters on the
        // segmented control (Overdue shows upcomingCount, Upcoming shows
        // overdueCount) are populated at launch — otherwise the opposite
        // tab's `.task` wouldn't fire until the user tapped it.
        .task {
            handleIntentRequest(intentRouter.request)
            async let overdueLoad: Void = overdueVM.load()
            async let upcomingLoad: Void = upcomingVM.load()
            _ = await (overdueLoad, upcomingLoad)
        }
        .accessibilityIdentifier("root.tabs")
        // After the identifier: the banner sits outside the tab view, and an
        // identifier on its container would replace the banner's own.
        .modifier(EntitlementChrome(store: entitlement))
    }

    @available(iOS 18.0, *)
    private var modernTabView: some View {
        TabView(selection: $navigation.selected) {
            Tab("Overdue", systemImage: "exclamationmark.circle", value: FondestTab.overdue) {
                overdueRoot
            }

            Tab("Upcoming", systemImage: "calendar", value: FondestTab.upcoming) {
                upcomingRoot
            }

            Tab(
                "Contacts",
                systemImage: "person.2",
                value: FondestTab.contacts,
                role: .search
            ) {
                contactsRoot
            }

            Tab("Settings", systemImage: "gearshape", value: FondestTab.settings) {
                settingsRoot
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }

    private var legacyTabView: some View {
        TabView(selection: $navigation.selected) {
            overdueRoot
                .tabItem { Label("Overdue", systemImage: "exclamationmark.circle") }
                .tag(FondestTab.overdue)

            upcomingRoot
                .tabItem { Label("Upcoming", systemImage: "calendar") }
                .tag(FondestTab.upcoming)

            contactsRoot
                .tabItem { Label("Contacts", systemImage: "person.2") }
                .tag(FondestTab.contacts)

            settingsRoot
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(FondestTab.settings)
        }
    }

    private var overdueRoot: some View {
        NavigationStack(path: $navigation.overduePath) {
            // No `onTapContact` any more (round 12): row tap previews the
            // channel action instead of pushing Contact Detail — see
            // `OverdueRow`'s doc comment. `navigationDestination` below is
            // kept, not removed: nothing pushes onto `overduePath` from
            // this screen today, but the destination itself costs nothing
            // to leave wired, and ripping it (plus the transition
            // namespace below) out is a separate call this round didn't
            // ask for — flagged in the round-12 report rather than done
            // unilaterally.
            OverdueScreen(
                viewModel: overdueVM,
                accessibilityEffects: .live,
                upcomingCount: upcomingVM.totalCount,
                onSwitchToUpcoming: { navigation.selected = .upcoming },
                rowActionAnnouncer: RowActionAnnouncer()
            )
            .navigationDestination(for: UUID.self) { contactId in
                contactDetail(for: contactId)
            }
        }
        .environment(\.fondestContactTransitionNamespace, overdueContactTransition)
    }

    private var upcomingRoot: some View {
        NavigationStack(path: $navigation.upcomingPath) {
            // See `overdueRoot`'s matching comment above — same reasoning.
            UpcomingScreen(
                viewModel: upcomingVM,
                accessibilityEffects: .live,
                overdueCount: overdueVM.overdueCount,
                onSwitchToOverdue: { navigation.selected = .overdue },
                rowActionAnnouncer: RowActionAnnouncer()
            )
            .navigationDestination(for: UUID.self) { contactId in
                contactDetail(for: contactId)
            }
        }
        .environment(\.fondestContactTransitionNamespace, upcomingContactTransition)
    }

    private var contactsRoot: some View {
        NavigationStack(path: $navigation.contactsPath) {
            AllContactsScreen(
                viewModel: Self.makeAllContactsViewModel(runtime: runtime),
                searchText: $navigation.contactsSearchText,
                reconciliationGeneration: reconciliationGeneration
            )
            .navigationDestination(for: UUID.self) { contactId in
                contactDetail(for: contactId)
            }
        }
        .environment(\.fondestContactTransitionNamespace, contactsContactTransition)
    }

    private var settingsRoot: some View {
        NavigationStack(path: $navigation.settingsPath) {
            settingsScreen
                .navigationDestination(for: FondestSettingsRoute.self) { route in
                    settingsDestination(for: route)
                }
        }
    }

    private func handleIntentRequest(_ request: FondestIntentRouter.Request?) {
        guard let request else { return }
        navigation.open(request)
        intentRouter.consume(request.id)
    }

    @ViewBuilder
    private func settingsDestination(for route: FondestSettingsRoute) -> some View {
        switch route {
        case .reminderWindows:
            ReminderWindowsScreen(viewModel: Self.makeReminderWindowsViewModel(
                runtime: runtime, upcoming: upcomingVM, entitlement: entitlement
            ))
        case .mergeDuplicates:
            MergeDuplicatesScreen(viewModel: mergeDuplicatesVM)
        case .transparency:
            TransparencyScreen()
        case .starterContacts:
            let access = contactsAccessVM?.status
            StarterContactsScreen(
                viewModel: Self.makeStarterContactsViewModel(runtime: runtime, entitlement: entitlement),
                showsLimitedAccessNote: access == .limited,
                contactsAccessIsOff: access == .denied || access == .restricted || access == .notDetermined,
                onFinish: {
                    // Pops only when the starter picker is the top route, so a
                    // save that finishes after Back can't pop another screen.
                    // Known gap (R65): if the picker was popped and pushed
                    // again, an older save can still pop the new one.
                    if navigation.settingsPath.last == .starterContacts { navigation.settingsPath.removeLast() }
                }
            )
        }
    }

    /// Factory for a Contact Detail destination. A fresh VM is created per
    /// push so navigating two different contacts in a row shows the right
    /// data (relying on SwiftUI view identity alone would recycle the old
    /// VM).
    @ViewBuilder
    private func contactDetail(for contactId: UUID) -> some View {
        ContactDetailScreen(
            viewModel: Self.makeContactDetailViewModel(
                contactId: contactId,
                runtime: runtime,
                entitlement: entitlement
            ),
            accessibilityEffects: .live,
            rowActionAnnouncer: RowActionAnnouncer(),
            makeWindowEditor: {
                Self.makeContactWindowEditor(contactId: $0, runtime: runtime, entitlement: entitlement)
            },
            makeChannelChoice: {
                Self.makeChannelChoiceViewModel(contact: $0, runtime: runtime, entitlement: entitlement)
            },
            makeEditor: { Self.makeEditContactViewModel(contact: $0, runtime: runtime, entitlement: entitlement) }
        )
    }
}

#Preview("Splash") {
    SplashView()
}

#Preview("Tab root") {
    FondestTabRoot(runtime: .makeMock())
}
