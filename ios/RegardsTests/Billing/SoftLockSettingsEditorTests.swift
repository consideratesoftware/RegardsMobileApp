import Foundation
import Testing
@testable import Regards

/// TF-14 follow-up. The Settings global window editor and the Settings
/// starter picker check the lock on Save, as Contact Detail's editors do. A
/// locked Save writes nothing, keeps the screen's edits and opens the
/// paywall. After an unlock the same screen's next Save writes, with no
/// reopen. Skip and the picks stay free: they change only screen state.
///
/// The window editor is built through `makeReminderWindowsViewModel`, so a
/// factory that drops the store fails here.
@MainActor
struct SoftLockSettingsEditorTests {
    typealias Saves = StarterContactsViewModelSaveTests

    /// Counts `onSaved` calls and keeps the ids each one got.
    @MainActor
    final class SavedIds {
        private(set) var calls: [[UUID]] = []
        func record(_ ids: [UUID]) { calls.append(ids) }
    }

    // MARK: Global window editor

    @Test("A global window Save after the trial ended while the editor was open writes nothing")
    func globalWindowSaveAfterTrialEndedWritesNothing() async throws {
        let runtime = AppRuntime.makeMock()
        let upcoming = RegardsTabRoot.makeUpcomingViewModel(runtime: runtime)
        let (store, endTrial) = try await SoftLockEditorTests.trialStore()
        let editor = RegardsTabRoot.makeReminderWindowsViewModel(
            runtime: runtime, upcoming: upcoming, entitlement: store
        )
        await editor.load()
        let before = try await runtime.environment.window.fetchGlobal()
        let upcomingBefore = upcoming.window
        editor.draft.digestHorizonDays = before.digestHorizonDays == 7 ? 30 : 7
        let draft = editor.draft
        endTrial()

        #expect(await editor.save() == false)

        #expect(try await runtime.environment.window.fetchGlobal() == before)
        #expect(upcoming.window == upcomingBefore)
        #expect(editor.draft == draft)
        #expect(editor.validationMessage == nil)
        #expect(editor.reschedulesStarted == 0)
        #expect(store.isPaywallPresented)
    }

    @Test("After buying the unlock, the same global window editor's Save writes")
    func globalWindowSaveGoesThroughAfterUnlock() async throws {
        let runtime = AppRuntime.makeMock()
        let upcoming = RegardsTabRoot.makeUpcomingViewModel(runtime: runtime)
        let locked = await lockedStore(.ended, now: MockRepositories.defaultNow)
        let store = locked.store
        let editor = RegardsTabRoot.makeReminderWindowsViewModel(
            runtime: runtime, upcoming: upcoming, entitlement: store
        )
        await editor.load()
        let before = try await runtime.environment.window.fetchGlobal()
        let newHorizon = before.digestHorizonDays == 7 ? 30 : 7
        editor.draft.digestHorizonDays = newHorizon
        #expect(await editor.save() == false)
        #expect(try await runtime.environment.window.fetchGlobal() == before)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(await editor.save())

        #expect(try await runtime.environment.window.fetchGlobal().digestHorizonDays == newHorizon)
        #expect(upcoming.horizonDays == newHorizon)
    }

    @Test(
        "A global window Save writes as before during the trial, with lifetime and with no store",
        arguments: [DebugBilling.Scenario?.some(.trial), .some(.lifetime), nil]
    )
    func globalWindowSaveWritesWhenUnlocked(scenario: DebugBilling.Scenario?) async throws {
        let runtime = AppRuntime.makeMock()
        let upcoming = RegardsTabRoot.makeUpcomingViewModel(runtime: runtime)
        var store: EntitlementStore?
        if let scenario { store = await lockedStore(scenario, now: MockRepositories.defaultNow).store }
        let editor = RegardsTabRoot.makeReminderWindowsViewModel(
            runtime: runtime, upcoming: upcoming, entitlement: store
        )
        await editor.load()
        let before = try await runtime.environment.window.fetchGlobal()
        let newHorizon = before.digestHorizonDays == 7 ? 30 : 7
        editor.draft.digestHorizonDays = newHorizon

        #expect(await editor.save())

        #expect(try await runtime.environment.window.fetchGlobal().digestHorizonDays == newHorizon)
        #expect(editor.reschedulesStarted == 1)
        #expect(store?.isPaywallPresented != true)
    }

    // MARK: Starter picker

    @Test("A starter Save after the trial ended while the picker was open writes nothing and keeps the pick")
    func starterSaveAfterTrialEndedWritesNothing() async throws {
        let contacts = try Saves.store()
        let ana = Saves.person("Ana")
        let cy = Saves.person("Cy")
        for person in [ana, cy] { try await contacts.upsert(person) }
        let (store, endTrial) = try await SoftLockEditorTests.trialStore()
        let saved = SavedIds()
        let viewModel = StarterContactsViewModel(
            contacts: contacts, announce: { _ in }, entitlement: store, onSaved: { saved.record($0) }
        )
        await viewModel.load()
        viewModel.toggle(ana.id)
        endTrial()

        #expect(await viewModel.save() == false)

        #expect(try await Saves.trackedInStore(contacts).isEmpty)
        #expect(saved.calls.isEmpty)
        #expect(viewModel.isSelected(ana.id))
        #expect(viewModel.canSave)
        #expect(!viewModel.isFinished)
        #expect(viewModel.savesStarted == 0)
        #expect(viewModel.statusMessage == nil)
        #expect(store.isPaywallPresented)
    }

    @Test("After buying the unlock, the same starter picker's Save writes")
    func starterSaveGoesThroughAfterUnlock() async throws {
        let contacts = try Saves.store()
        let ana = Saves.person("Ana")
        let cy = Saves.person("Cy")
        for person in [ana, cy] { try await contacts.upsert(person) }
        let locked = await lockedStore(.ended, now: MockRepositories.defaultNow)
        let store = locked.store
        let saved = SavedIds()
        let viewModel = StarterContactsViewModel(
            contacts: contacts, announce: { _ in }, entitlement: store, onSaved: { saved.record($0) }
        )
        await viewModel.load()
        viewModel.toggle(ana.id)
        #expect(await viewModel.save() == false)
        #expect(try await Saves.trackedInStore(contacts).isEmpty)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(await viewModel.save())

        #expect(try await Saves.trackedInStore(contacts) == [ana.id: StarterContactsViewModel.defaultCadenceDays])
        #expect(saved.calls == [[ana.id]])
        #expect(viewModel.isFinished)
    }

    @Test(
        "A starter Save writes as before during the trial, with lifetime and with no store",
        arguments: [DebugBilling.Scenario?.some(.trial), .some(.lifetime), nil]
    )
    func starterSaveWritesWhenUnlocked(scenario: DebugBilling.Scenario?) async throws {
        let contacts = try Saves.store()
        let ana = Saves.person("Ana")
        try await contacts.upsert(ana)
        var store: EntitlementStore?
        if let scenario { store = await lockedStore(scenario, now: MockRepositories.defaultNow).store }
        let saved = SavedIds()
        let viewModel = StarterContactsViewModel(
            contacts: contacts, announce: { _ in }, entitlement: store, onSaved: { saved.record($0) }
        )
        await viewModel.load()
        viewModel.toggle(ana.id)

        #expect(await viewModel.save())

        #expect(try await Saves.trackedInStore(contacts) == [ana.id: StarterContactsViewModel.defaultCadenceDays])
        #expect(saved.calls == [[ana.id]])
        #expect(store?.isPaywallPresented != true)
    }

    @Test("Skip while locked leaves the picker, writes nothing and asks for no paywall")
    func starterSkipWhileLockedWritesNothingAndLeaves() async throws {
        let contacts = try Saves.store()
        let ana = Saves.person("Ana")
        try await contacts.upsert(ana)
        let store = await lockedStore(.ended, now: MockRepositories.defaultNow).store
        let saved = SavedIds()
        let viewModel = StarterContactsViewModel(
            contacts: contacts, announce: { _ in }, entitlement: store, onSaved: { saved.record($0) }
        )
        await viewModel.load()
        viewModel.toggle(ana.id)

        #expect(viewModel.skip())

        #expect(viewModel.isFinished)
        #expect(try await Saves.trackedInStore(contacts).isEmpty)
        #expect(saved.calls.isEmpty)
        #expect(!store.isPaywallPresented)
    }

    @Test("The Settings starter factory passes the store, so a locked Save writes nothing")
    func settingsStarterFactoryPassesTheStore() async throws {
        let runtime = AppRuntime.makeMock()
        let store = await lockedStore(.ended, now: MockRepositories.defaultNow).store
        let picker = RegardsTabRoot.makeStarterContactsViewModel(runtime: runtime, entitlement: store)
        await picker.load()
        // Unpicking a tracked contact always changes the picks; picking one
        // could hit the cap of 3.
        let contact = try #require(picker.contacts.first { picker.isSelected($0.id) })
        #expect(picker.toggle(contact.id))
        #expect(picker.canSave)

        #expect(await picker.save() == false)

        let stored = try #require(try await runtime.environment.contacts.fetchAll().first { $0.id == contact.id })
        #expect(stored.isCadenceEligible)
        #expect(stored.cadenceDays == contact.cadenceDays)
        #expect(store.isPaywallPresented)
    }

    // MARK: Default channel

    /// A mock runtime with the default on SMS and one contact whose SMS came
    /// from its card, so a change to Email rewrites it.
    private static func defaultChannelWorld() async throws -> (runtime: AppRuntime, contact: Contact) {
        let runtime = AppRuntime.makeMock()
        var profile = try await runtime.environment.profile.fetch()
        profile.defaultChannel = .sms
        try await runtime.environment.profile.save(profile)
        let phone = "+14155550100"
        let contact = Contact(
            systemContactRef: "lock-default-channel", displayName: "Dee",
            preferredChannel: .sms, preferredChannelValue: phone,
            phoneNumbers: [phone], emailAddresses: ["dee@example.com"],
            createdAt: MockRepositories.defaultNow
        )
        try await runtime.environment.contacts.upsert(contact)
        return (runtime, contact)
    }

    private static func defaultChannelModel(
        _ runtime: AppRuntime, entitlement: EntitlementStore?, passes: PassCount
    ) -> DefaultChannelViewModel {
        DefaultChannelViewModel(
            profile: runtime.environment.profile,
            contacts: runtime.environment.contacts,
            reschedule: { passes.runs += 1 },
            entitlement: entitlement
        )
    }

    @MainActor
    final class PassCount {
        var runs = 0
    }

    @Test("A default channel pick after the trial ended while the row was open writes nothing")
    func defaultChannelPickAfterTrialEndedWritesNothing() async throws {
        let (runtime, contact) = try await Self.defaultChannelWorld()
        let (store, endTrial) = try await SoftLockEditorTests.trialStore()
        let passes = PassCount()
        let viewModel = Self.defaultChannelModel(runtime, entitlement: store, passes: passes)
        await viewModel.load()
        endTrial()

        #expect(await viewModel.choose(.email) == false)

        #expect(try await runtime.environment.profile.fetch().defaultChannel == .sms)
        #expect(try await runtime.environment.contacts.fetch(id: contact.id)?.preferredChannel == .sms)
        #expect(viewModel.selection == .sms)
        #expect(viewModel.errorMessage == nil)
        #expect(passes.runs == 0)
        #expect(store.isPaywallPresented)
    }

    @Test("After buying the unlock, the same default channel row's pick writes")
    func defaultChannelPickGoesThroughAfterUnlock() async throws {
        let (runtime, contact) = try await Self.defaultChannelWorld()
        let store = await lockedStore(.ended, now: MockRepositories.defaultNow).store
        let passes = PassCount()
        let viewModel = Self.defaultChannelModel(runtime, entitlement: store, passes: passes)
        await viewModel.load()
        #expect(await viewModel.choose(.email) == false)
        #expect(try await runtime.environment.profile.fetch().defaultChannel == .sms)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(await viewModel.choose(.email))

        #expect(try await runtime.environment.profile.fetch().defaultChannel == .email)
        #expect(try await runtime.environment.contacts.fetch(id: contact.id)?.preferredChannel == .email)
        #expect(viewModel.selection == .email)
        #expect(passes.runs == 1)
    }

    @Test("The default channel factory passes the store, so a locked pick writes nothing")
    func defaultChannelFactoryPassesTheStore() async throws {
        let (runtime, contact) = try await Self.defaultChannelWorld()
        let store = await lockedStore(.ended, now: MockRepositories.defaultNow).store
        let viewModel = RegardsTabRoot.makeDefaultChannelViewModel(runtime: runtime, entitlement: store)
        await viewModel.load()
        let profileBefore = try await runtime.environment.profile.fetch()
        let contactBefore = try await runtime.environment.contacts.fetch(id: contact.id)

        #expect(await viewModel.choose(.email) == false)

        #expect(try await runtime.environment.profile.fetch() == profileBefore)
        #expect(try await runtime.environment.contacts.fetch(id: contact.id) == contactBefore)
        #expect(store.isPaywallPresented)
    }

    @Test(
        "A default channel pick writes as before during the trial, with lifetime and with no store",
        arguments: [DebugBilling.Scenario?.some(.trial), .some(.lifetime), nil]
    )
    func defaultChannelPickWritesWhenUnlocked(scenario: DebugBilling.Scenario?) async throws {
        let (runtime, contact) = try await Self.defaultChannelWorld()
        var store: EntitlementStore?
        if let scenario { store = await lockedStore(scenario, now: MockRepositories.defaultNow).store }
        let passes = PassCount()
        let viewModel = Self.defaultChannelModel(runtime, entitlement: store, passes: passes)
        await viewModel.load()

        #expect(await viewModel.choose(.email))

        #expect(try await runtime.environment.profile.fetch().defaultChannel == .email)
        #expect(try await runtime.environment.contacts.fetch(id: contact.id)?.preferredChannel == .email)
        #expect(passes.runs == 1)
        #expect(store?.isPaywallPresented != true)
    }
}
