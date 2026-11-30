import Foundation
import Testing
@testable import Fondest

/// Merge, unmerge and Skip on Merge Duplicates (TF-10, §10 item 6). Merge and
/// unmerge run through `SchedulingPass.regroup`; Skip stores the pair key.
@MainActor
struct MergeDuplicatesWriteTests {

    /// 2 overdue cards that share a phone, both scheduled.
    private static func pairWorld(
        failUpsertsForContact: UUID? = nil, runFirst: Bool = true
    ) async throws -> (MergeWorld, Contact, Contact) {
        let world = try await MergeWorld(failUpsertsForContact: failUpsertsForContact)
        let first = try await world.add(1, name: "Mom", phones: ["+14155550101"])
        let second = try await world.add(2, name: "Mom", phones: ["+1 415 555 0101"])
        if runFirst { try await world.fixture.pass.runFull() }
        return (world, first, second)
    }

    @Test("Merge stores the group under the chosen primary and runs the pass")
    func mergePersistsTheGroupAndRunsThePass() async throws {
        let (world, first, second) = try await Self.pairWorld()
        #expect(try await world.fixture.cadenceRow(second) != nil, "Setup: both cards are scheduled.")
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)

        #expect(await viewModel.merge(candidateId: candidate.id))

        let group = try #require(try await world.groups.fetchAll().first)
        #expect(group.primaryContactId == first.id)
        #expect(group.createdBy == .suggestionAccepted)
        #expect(try await world.card(first.id)?.contactGroupId == group.id)
        #expect(try await world.card(second.id)?.contactGroupId == group.id)
        #expect(try await world.fixture.cadenceRow(first) != nil)
        #expect(try await world.fixture.cadenceRow(second) == nil, "The pass cancelled the absorbed card's row.")
        #expect(viewModel.candidates.isEmpty)
        #expect(viewModel.merged.map(\.names) == [["Mom", "Mom"]])
        #expect(viewModel.alertMessage == nil)
        #expect(!viewModel.isSaving)
    }

    @Test("Merging a card with a grouped card adds it to that group")
    func mergeIntoAnExistingGroupAddsTheCard() async throws {
        let world = try await MergeWorld()
        let face = try await world.add(1, name: "Ann", phones: ["+14155550101"])
        let mate = try await world.add(2, name: "Ann B", phones: ["+14155550202"])
        let newcomer = try await world.add(3, name: "Ann C", phones: ["+1 415 555 0202"])
        let group = try await world.group(1, primary: face, memberIds: [face.id, mate.id])
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first {
            $0.id == MergeDuplicatesViewModel.pairKey(mate.id, newcomer.id)
        })
        viewModel.setPrimary(for: candidate.id, isA: candidate.a.contactId == newcomer.id)

        #expect(await viewModel.merge(candidateId: candidate.id))

        #expect(try await world.groups.fetchAll().map(\.id) == [group.id])
        for card in [face, mate, newcomer] {
            #expect(try await world.card(card.id)?.contactGroupId == group.id)
        }
        #expect(viewModel.merged.count == 1)
        #expect(viewModel.merged.first?.names.count == 3)
    }

    /// The detector pairs M, a non-face member of F's group, with B. Before the fix the default
    /// primary was M or B, and Merge made it the face, so F's reminders moved to another card
    /// without the user choosing that.
    @Test("Merging into a group with the default choice keeps the group's face")
    func mergeIntoAGroupKeepsItsFaceByDefault() async throws {
        let world = try await MergeWorld()
        let face = try await world.add(1, name: "Ann", phones: ["+14155550101"])
        let mate = try await world.add(2, name: "Ann B", phones: ["+14155550202"])
        let newcomer = try await world.add(3, name: "Ann C", phones: ["+1 415 555 0202"])
        let group = try await world.group(1, primary: face, memberIds: [face.id, mate.id])
        try await world.fixture.pass.runFull()
        let faceRow = try #require(try await world.fixture.cadenceRow(face))
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first {
            $0.id == MergeDuplicatesViewModel.pairKey(mate.id, newcomer.id)
        })
        #expect(candidate.keptFace?.contactId == face.id)

        #expect(await viewModel.merge(candidateId: candidate.id))

        let stored = try #require(try await world.groups.fetch(id: group.id))
        #expect(stored.primaryContactId == face.id)
        #expect(stored.displayName == "Ann")
        #expect(try await world.card(newcomer.id)?.contactGroupId == group.id)
        #expect(try await world.fixture.cadenceRow(face) == faceRow)
        #expect(try await world.fixture.cadenceRow(newcomer) == nil)
        #expect(viewModel.merged.first?.names.first == "Ann")
    }

    @Test("Picking a tile clears the kept face")
    func pickingATileClearsTheKeptFace() async throws {
        let world = try await MergeWorld()
        let face = try await world.add(1, name: "Ann", phones: ["+14155550101"])
        let mate = try await world.add(2, name: "Ann B", phones: ["+14155550202"])
        try await world.add(3, name: "Ann C", phones: ["+1 415 555 0202"])
        _ = try await world.group(1, primary: face, memberIds: [face.id, mate.id])
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        #expect(candidate.keptFace != nil)

        viewModel.setPrimary(for: candidate.id, isA: true)

        #expect(viewModel.candidates.first?.keptFace == nil)
    }

    @Test("A pair from 2 groups unites both groups under the chosen primary")
    func mergeOfTwoGroupsUnitesThem() async throws {
        let world = try await MergeWorld()
        let first = try await world.add(1, name: "Ann", phones: ["+14155550101"])
        let firstMate = try await world.add(2, name: "Ann B", phones: ["+14155550202"])
        let second = try await world.add(3, name: "Ann C", phones: ["+1 415 555 0101"])
        let secondMate = try await world.add(4, name: "Ann D", phones: ["+14155550404"])
        let firstGroup = try await world.group(1, primary: first, memberIds: [first.id, firstMate.id])
        _ = try await world.group(2, primary: second, memberIds: [second.id, secondMate.id])
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        #expect(candidate.id == MergeDuplicatesViewModel.pairKey(first.id, second.id))
        viewModel.setPrimary(for: candidate.id, isA: candidate.a.contactId == first.id)

        #expect(await viewModel.merge(candidateId: candidate.id))

        for card in [first, firstMate, second, secondMate] {
            #expect(try await world.card(card.id)?.contactGroupId == firstGroup.id)
        }
        #expect(try await world.fixture.pass.currentGrouping().faceId(of: secondMate.id) == first.id)
        #expect(viewModel.merged.map(\.names.count) == [4])
    }

    /// R11. Before TF-10 Skip was a muted label that did nothing.
    @Test("Skip stores the pair, so a new view model doesn't show it")
    func skipPersistsAcrossANewViewModel() async throws {
        let (world, first, second) = try await Self.pairWorld()
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        let writesBefore = await world.fixture.reminders.writeCount

        #expect(await viewModel.skip(candidateId: candidate.id))

        #expect(viewModel.candidates.isEmpty)
        let key = MergeDuplicatesViewModel.pairKey(first.id, second.id)
        #expect(try await world.groups.dismissedPairKeys() == [key])
        #expect(await world.fixture.reminders.writeCount == writesBefore, "Skip runs no pass.")
        let next = world.viewModel()
        await next.load()
        #expect(next.loadState == .loaded)
        #expect(next.candidates.isEmpty)
    }

    @Test("Unmerge deletes the group, schedules each card, and the suggestion comes back")
    func unmergeDeletesTheGroupAndTheCandidateReturns() async throws {
        let (world, first, second) = try await Self.pairWorld()
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        #expect(await viewModel.merge(candidateId: candidate.id))
        let group = try #require(viewModel.merged.first)

        #expect(await viewModel.unmerge(groupId: group.id))

        #expect(try await world.groups.fetchAll().isEmpty)
        #expect(try await world.card(first.id)?.contactGroupId == nil)
        #expect(try await world.card(second.id)?.contactGroupId == nil)
        #expect(viewModel.merged.isEmpty)
        #expect(viewModel.candidates.map(\.id) == [candidate.id])
        #expect(try await world.fixture.cadenceRow(first) != nil)
        #expect(try await world.fixture.cadenceRow(second) != nil)
    }

    @Test("A failed merge write shows the alert and writes nothing")
    func failedMergeShowsTheAlertAndWritesNothing() async throws {
        let (world, first, second) = try await Self.pairWorld()
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        await world.groups.setFailsWrites(true)
        let writesBefore = await world.fixture.reminders.writeCount

        #expect(await viewModel.merge(candidateId: candidate.id) == false)

        #expect(viewModel.alertMessage == "Couldn't merge Mom and Mom. Try again.")
        #expect(try await world.groups.fetchAll().isEmpty)
        #expect(try await world.card(first.id)?.contactGroupId == nil)
        #expect(try await world.card(second.id)?.contactGroupId == nil)
        #expect(await world.fixture.reminders.writeCount == writesBefore)
        #expect(viewModel.candidates.map(\.id) == [candidate.id])
        #expect(!viewModel.isSaving)
    }

    /// A reconcile archived a card after the screen loaded, so the group write refuses the pair.
    /// Before the fix the stale pair stayed, and every retry showed the same alert.
    @Test("A refused merge reloads, so a pair with an archived card leaves the list")
    func refusedMergeDropsAPairWithAnArchivedCard() async throws {
        let (world, _, second) = try await Self.pairWorld()
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        try await world.fixture.repositories.contacts.archive(id: second.id, at: PassFixture.at("2026-06-10 09:00"))

        #expect(await viewModel.merge(candidateId: candidate.id) == false)

        #expect(viewModel.alertMessage == "Couldn't merge Mom and Mom. Try again.")
        #expect(try await world.groups.fetchAll().isEmpty)
        #expect(viewModel.candidates.isEmpty)
        #expect(viewModel.loadState == .loaded)
    }

    /// The merge lands, then the screen's read fails. Before the fix Try Again (`load()`) returned at
    /// once, so the screen stayed on the load error until the user left it.
    @Test("A failed read after a merge shows the load error, and Try Again reads again")
    func failedReadAfterAMergeCanBeRetried() async throws {
        let (world, first, _) = try await Self.pairWorld()
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        await world.groups.setFailsReads(true)

        #expect(await viewModel.merge(candidateId: candidate.id))

        #expect(viewModel.loadState == .failed)
        #expect(try await world.card(first.id)?.contactGroupId != nil, "The merge stands.")
        await world.groups.setFailsReads(false)
        await viewModel.load()
        #expect(viewModel.loadState == .loaded)
        #expect(viewModel.merged.count == 1)
        #expect(viewModel.candidates.isEmpty)
    }

    @Test("A failed pass after the merge landed keeps the merge and shows no alert")
    func passFailureAfterAMergeKeepsTheMerge() async throws {
        let primaryId = try MergeWorld.id(1)
        let (world, first, second) = try await Self.pairWorld(failUpsertsForContact: primaryId, runFirst: false)
        let viewModel = world.viewModel()
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        #expect(candidate.primaryIsA && candidate.a.contactId == first.id)

        #expect(await viewModel.merge(candidateId: candidate.id))

        #expect(viewModel.alertMessage == nil)
        let group = try #require(try await world.groups.fetchAll().first)
        #expect(try await world.card(second.id)?.contactGroupId == group.id)
        #expect(viewModel.merged.map(\.id) == [group.id])
        #expect(viewModel.candidates.isEmpty)
    }
}
