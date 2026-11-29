import Foundation
import Testing
@testable import Regards

/// TF-14 part 2. While the trial has ended, Edit Contact's Save writes
/// nothing, opens the paywall and keeps every typed value. Trial and lifetime
/// save as before. A clean form never asks for the paywall.
@MainActor
struct EditContactViewModelLockTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let ref = "edit-lock-leia"
    private static let phone = "+15551234567"

    private static let card = ContactCard(
        givenName: "Leia", familyName: "Organa",
        phones: [ContactCard.Entry(id: "p1", labelText: "mobile", value: phone)]
    )

    private static let contact = Contact(
        systemContactRef: ref, displayName: "Leia Organa", tracked: true, cadenceDays: 14,
        preferredChannel: .sms, preferredChannelValue: phone,
        phoneNumbers: [phone],
        createdAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    private func loadedViewModel(
        _ scenario: DebugBilling.Scenario
    ) async throws -> (EditContactViewModel, FakeContactsWriter, EntitlementStore) {
        let (viewModel, writer, store, _) = try await loadedViewModelAndRepositories(scenario)
        return (viewModel, writer, store)
    }

    private func loadedViewModelAndRepositories(
        _ scenario: DebugBilling.Scenario
    ) async throws -> (EditContactViewModel, FakeContactsWriter, EntitlementStore, any ContactRepository) {
        let store = await lockedStore(scenario, now: Self.now).store
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            profile: repositories.profile, runPass: { _ in }, announce: { _ in },
            entitlement: store
        )
        await viewModel.load()
        return (viewModel, writer, store, repositories.contacts)
    }

    @Test("A locked Save writes nothing, keeps the typing and asks for the paywall")
    func lockedSaveWritesNothingAndKeepsTyping() async throws {
        let (viewModel, writer, store) = try await loadedViewModel(.ended)
        viewModel.givenName = "Ben"

        #expect(await viewModel.save() == false)

        #expect(writer.receivedEdits.isEmpty)
        #expect(viewModel.givenName == "Ben")
        #expect(viewModel.isDirty)
        #expect(viewModel.state == .form)
        #expect(store.isPaywallPresented)
    }

    @Test("A locked Save leaves the stored contact as it was")
    func lockedSaveLeavesStoredContactUnchanged() async throws {
        let (viewModel, _, _, contacts) = try await loadedViewModelAndRepositories(.ended)
        viewModel.givenName = "Ben"
        viewModel.familyName = "Solo"

        #expect(await viewModel.save() == false)

        let stored = try #require(try await contacts.fetch(id: Self.contact.id))
        #expect(stored.displayName == "Leia Organa")
        #expect(stored.cadenceDays == 14)
        #expect(stored.preferredChannel == .sms)
        #expect(stored.preferredChannelValue == Self.phone)
    }

    @Test("Trial and lifetime Save writes as before", arguments: [DebugBilling.Scenario.trial, .lifetime])
    func trialAndLifetimeSaveWritesAsBefore(_ scenario: DebugBilling.Scenario) async throws {
        let (viewModel, writer, store) = try await loadedViewModel(scenario)
        viewModel.givenName = "Ben"

        #expect(await viewModel.save())

        #expect(writer.receivedEdits.count == 1)
        #expect(store.isPaywallPresented == false)
    }

    @Test("A clean form's Save while locked returns false and asks nothing")
    func cleanFormLockedDoesNotAskPaywall() async throws {
        let (viewModel, writer, store) = try await loadedViewModel(.ended)

        #expect(await viewModel.save() == false)

        #expect(writer.receivedEdits.isEmpty)
        #expect(store.isPaywallPresented == false)
    }

    // MARK: With TF-09's Close while saving

    @Test("A locked Save starts no save, so the form keeps Cancel and Close never counts")
    func lockedSaveStartsNoSave() async throws {
        let (viewModel, writer, store) = try await loadedViewModel(.ended)
        viewModel.givenName = "Ben"

        #expect(await viewModel.save() == false)

        // As for any dirty form: Cancel (and its Discard alert) replaces
        // Back, and Close, which shows only while saving, stays hidden.
        #expect(!viewModel.isSaving)
        #expect(viewModel.isDirty)
        #expect(viewModel.replacesBack)
        viewModel.leaveDuringSave()
        #expect(!viewModel.leftDuringSave)
        #expect(writer.receivedEdits.isEmpty)
        #expect(store.isPaywallPresented)
    }

    @Test("Unlock, then Save, then leave during the held save: it saves once and Close counts")
    func unlockThenSaveThenLeaveDuringTheSave() async throws {
        let (store, _) = await lockedStore(.ended, now: Self.now)
        let repositories = try RepositoryContractBackend.grdb.makeRepositories()
        try await repositories.contacts.upsert(Self.contact)
        let writer = FakeContactsWriter(cards: [Self.ref: Self.card])
        let gate = AsyncGate()
        let passes = EditContactViewModelRaceTests.Spoken()
        let viewModel = EditContactViewModel(
            contact: Self.contact, writer: writer, contacts: repositories.contacts,
            profile: repositories.profile,
            runPass: { _ in
                passes.lines.append("pass")
                await gate.wait()
            },
            announce: { _ in }, entitlement: store
        )
        await viewModel.load()
        viewModel.givenName = "Ben"
        #expect(await viewModel.save() == false)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(!viewModel.isLocked)
        #expect(viewModel.givenName == "Ben", "The typing survives the paywall.")

        let saving = Task { await viewModel.save() }
        await gate.waitUntilArrived()
        // The card came back, so the form is clean, but the save still runs.
        #expect(viewModel.isSaving)
        #expect(viewModel.replacesBack, "Close stays up until the save ends.")
        viewModel.leaveDuringSave()
        #expect(viewModel.leftDuringSave)
        #expect(await viewModel.save() == false, "A second save while one runs writes nothing.")

        await gate.open()
        #expect(await saving.value)
        #expect(writer.receivedEdits.count == 1)
        #expect(passes.lines.count == 1)
        #expect(!viewModel.replacesBack)
        let stored = try #require(try await repositories.contacts.fetch(id: Self.contact.id))
        #expect(stored.displayName == "Ben Organa")
    }
}
