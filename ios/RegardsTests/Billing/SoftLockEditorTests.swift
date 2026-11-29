import Foundation
import Testing
@testable import Regards

/// TF-14 part 2. Contact Detail checks the lock when a sheet or editor
/// opens. The trial can end while it stays open, so the channel pick and the
/// window editor's Save and reset check it again: they write nothing and
/// open the paywall. Log other says nothing for a pick the lock refused.
@MainActor
struct SoftLockEditorTests {
    typealias Fixtures = ReminderWindowEditorFixtures

    /// A store read as trial. `endTrial()` moves its clock past the trial
    /// end, so it locks with no refresh, as when the trial ends while a
    /// sheet or editor is open.
    private static func trialStore() async throws -> (store: EntitlementStore, endTrial: () -> Void) {
        let now = Fixtures.now
        let clock = MutableClock(now)
        let store = EntitlementStore(
            billing: DebugBilling(entitlement: .trial, clock: { now }),
            profile: ScriptedProfileRepository(trialStartedAt: nil),
            clock: { clock.now() }
        )
        await store.refresh()
        #expect(!store.isLocked)
        let end = try #require(store.trialEndsAt)
        return (store, { clock.advance(by: end.timeIntervalSince(clock.now()) + 60) })
    }

    @Test("A channel pick after the trial ended while the sheet was open writes nothing and opens the paywall")
    func channelPickAfterTrialEndedWritesNothing() async throws {
        let world = try await Fixtures.makeWorld()
        let (store, endTrial) = try await Self.trialStore()
        var passes = 0
        let viewModel = ChannelChoiceViewModel(
            contact: world.target,
            contacts: world.environment.contacts,
            profile: world.environment.profile,
            runPass: { _ in passes += 1 },
            entitlement: store
        )
        let before = try await world.snapshot()
        endTrial()

        #expect(await viewModel.choose(.channel(.inPerson)) == nil)

        #expect(try await world.snapshot() == before)
        #expect(passes == 0)
        #expect(store.isPaywallPresented)
    }

    @Test("A window Save after the trial ended while the editor was open writes nothing and keeps the draft")
    func windowSaveAfterTrialEndedWritesNothing() async throws {
        let world = try await Fixtures.makeWorld()
        let (store, endTrial) = try await Self.trialStore()
        let recorder = Fixtures.SaveRecorder()
        let editor = ReminderWindowsViewModel(
            target: .contact(world.target.id),
            window: world.environment.window,
            contacts: world.environment.contacts,
            clock: { Fixtures.now },
            entitlement: store,
            onSaved: { recorder.record($0) }
        )
        await editor.load()
        editor.draft.allowedDays = .saturday
        let draft = editor.draft
        let before = try await world.snapshot()
        endTrial()

        #expect(await editor.save() == false)

        #expect(try await world.snapshot() == before)
        #expect(recorder.windows.isEmpty)
        #expect(editor.draft == draft)
        #expect(editor.validationMessage == nil)
        #expect(store.isPaywallPresented)
    }

    @Test("A window reset after the trial ended while the editor was open keeps the override")
    func windowResetAfterTrialEndedWritesNothing() async throws {
        let world = try await Fixtures.makeWorld(targetOverride: Fixtures.bystanderOverride)
        let (store, endTrial) = try await Self.trialStore()
        let recorder = Fixtures.SaveRecorder()
        let editor = ReminderWindowsViewModel(
            target: .contact(world.target.id),
            window: world.environment.window,
            contacts: world.environment.contacts,
            clock: { Fixtures.now },
            entitlement: store,
            onSaved: { recorder.record($0) }
        )
        await editor.load()
        let before = try await world.snapshot()
        endTrial()

        #expect(await editor.resetToDefault() == false)

        #expect(try await world.snapshot() == before)
        #expect(recorder.windows.isEmpty)
        #expect(store.isPaywallPresented)
    }

    @Test("Log other says nothing for a pick the lock refused, and the usual lines otherwise")
    func logOtherAnnouncementSkipsALockedRefusal() {
        #expect(ContactDetailScreen.logOtherAnnouncement(
            succeeded: false, isLocked: true, channel: .email, name: "Sam"
        ) == nil)
        #expect(ContactDetailScreen.logOtherAnnouncement(
            succeeded: false, isLocked: false, channel: .email, name: "Sam"
        ) == "Couldn't log Email with Sam.")
        #expect(ContactDetailScreen.logOtherAnnouncement(
            succeeded: true, isLocked: false, channel: .email, name: "Sam"
        ) == "Logged Email with Sam")
    }
}
