import Foundation
import Testing
@testable import Regards

/// Contact Detail under virtual merges (TF-10, §10 item 4). Any card of a
/// group opens as the group: the face's cadence, reminders and actions, the
/// group's latest interaction, and every card's interactions. Before TF-10 a
/// member showed and acted on itself, which has no cadence row of its own.
@MainActor
struct ContactDetailViewModelGroupTests {
    @Test("A member opens as its group")
    func memberOpensAsTheGroup() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1, cadenceDays: 14, lastInteracted: "2026-05-01 10:00")
        let other = try await fixture.addContact(
            2, cadenceDays: nil, lastInteracted: "2026-06-05 10:00", tracked: false)
        _ = try await fixture.mergeGroup(primary, with: [other])
        let viewModel = fixture.detailViewModel(other)

        await viewModel.load()

        #expect(viewModel.contact?.id == primary.id)
        #expect(viewModel.cadenceLabel == CadenceDescriptor.describe(days: 14))
        #expect(viewModel.groupLastInteractedAt == PassFixture.at("2026-06-05 10:00"))
        #expect(viewModel.nextReminderDate == PassFixture.at("2026-06-19 18:00"))
        #expect(viewModel.overdueSummary.isOverdue == false)
        #expect(viewModel.contactID == other.id, "The push keeps the tapped card's id.")
    }

    /// The face (cadence 7) was last contacted 30 days ago, an archived member 1 day ago. The pass anchors the
    /// group on the member's date, so the screen must too. Fails on old code: "23 days overdue".
    @Test("An archived member holds the group's latest interaction")
    func archivedMemberHoldsTheGroupsLatestInteraction() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let face = try await fixture.addContact(1, cadenceDays: 7, lastInteracted: "2026-05-11 10:00")
        let member = try await fixture.addContact(2, cadenceDays: nil, lastInteracted: "2026-06-09 10:00")
        _ = try await fixture.mergeGroup(face, with: [member])
        try await fixture.repositories.contacts.archive(id: member.id, at: PassFixture.at("2026-06-10 09:00"))
        let viewModel = fixture.detailViewModel(face)

        await viewModel.load()

        #expect(viewModel.cards.map(\.id) == [face.id])
        #expect(viewModel.groupLastInteractedAt == PassFixture.at("2026-06-09 10:00"))
        #expect(viewModel.overdueSummary.isOverdue == false)
        #expect(viewModel.overdueSummary.days == 0)
    }

    @Test("Caught up on a member's Contact Detail clears the group's fired row")
    func caughtUpFromAMemberDetailClearsTheGroupRow() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2, lastInteracted: "2026-05-02 10:00")
        _ = try await fixture.mergeGroup(primary, with: [other])
        fixture.setNow("2026-06-10 18:30")
        try await fixture.pass.runFull()
        #expect(try await fixture.row(fixture.cadenceID(primary))?.state == .fired, "Setup: the group row fired.")
        let viewModel = fixture.detailViewModel(other)
        await viewModel.load()

        #expect(await viewModel.markCaughtUp())

        let row = try #require(try await fixture.cadenceRow(primary))
        #expect(row.firedCycle == PassFixture.at("2026-06-17 18:30"))
        #expect(row.state == .pending)
        #expect(try await fixture.cadenceRow(other) == nil)
        #expect(viewModel.overdueSummary.isOverdue == false)
    }

    @Test("The merged line names the group's other cards")
    func mergedWithTextListsTheOtherCards() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1)
        let second = try await fixture.addContact(2)
        let third = try await fixture.addContact(3)
        let alone = try await fixture.addContact(4)
        _ = try await fixture.mergeGroup(primary, with: [third, second])

        for card in [primary, second] {
            let viewModel = fixture.detailViewModel(card)
            await viewModel.load()
            #expect(viewModel.mergedWithText == "Merged with Pass 2 and Pass 3")
        }
        let single = fixture.detailViewModel(alone)
        await single.load()
        #expect(single.mergedWithText == nil)
        #expect(single.editChoices.isEmpty)
        #expect(ContactDetailViewModel.mergedWithText(names: ["A"]) == "Merged with A")
        #expect(ContactDetailViewModel.mergedWithText(names: ["A", "B", "C"]) == "Merged with A, B and C")
    }

    @Test("The interactions list shows the last 8 across every card")
    func interactionsListMergesEveryCard() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2)
        _ = try await fixture.mergeGroup(primary, with: [other])
        var logs: [InteractionLog] = []
        for day in 1...10 {
            let card = day.isMultiple(of: 2) ? primary : other
            let log = InteractionLog(
                contactId: card.id, occurredAt: PassFixture.at(String(format: "2026-05-%02d 10:00", day)),
                source: .manual, channel: .sms)
            try await fixture.repositories.interactions.append(log)
            logs.append(log)
        }
        let viewModel = fixture.detailViewModel(other)

        await viewModel.load()

        #expect(viewModel.interactions.map(\.id) == logs.reversed().prefix(8).map(\.id))
    }

    @Test("Edit choices tell same-name cards apart")
    func editChoiceLabelsDisambiguateSameNames() throws {
        let mom1 = Contact(systemContactRef: "mom-1", displayName: "Mom", phoneNumbers: ["+1 555 0100"])
        let mom2 = Contact(systemContactRef: "mom-2", displayName: "Mom", emailAddresses: ["mom@example.com"])
        let dad = Contact(systemContactRef: "dad", displayName: "Dad", phoneNumbers: ["+1 555 0101"])
        let bare1 = Contact(systemContactRef: "bare-1", displayName: "Luke")
        let bare2 = Contact(systemContactRef: "bare-2", displayName: "Luke")

        #expect(ContactDetailViewModel.editChoices(for: [mom1, mom2, dad]).map(\.label)
            == ["Mom, +1 555 0100", "Mom, mom@example.com", "Dad"])
        #expect(ContactDetailViewModel.editChoices(for: [bare1, bare2]).map(\.label)
            == ["Luke, card 1", "Luke, card 2"])
        #expect(ContactDetailViewModel.editChoices(for: [mom1, dad]).map(\.id) == [mom1.id, dad.id])
    }

    /// The group read fails: the screen shows the tapped card alone, as
    /// before TF-10, and still loads.
    @Test("A failed group read shows the tapped card")
    func groupingReadFailureShowsTheTappedCard() async throws {
        let fixture = try await PassFixture(backend: .grdb)
        let primary = try await fixture.addContact(1)
        let other = try await fixture.addContact(2)
        _ = try await fixture.mergeGroup(primary, with: [other])
        await fixture.reminders.setFetchFails(true)
        let viewModel = fixture.detailViewModel(other)

        await viewModel.load()

        #expect(viewModel.contact?.id == other.id)
        #expect(viewModel.cards.map(\.id) == [other.id])
        #expect(viewModel.mergedWithText == nil)
        #expect(viewModel.editChoices.isEmpty)
    }
}
