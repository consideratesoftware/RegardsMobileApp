import Foundation
import Testing
@testable import Regards

/// TF-14 on Merge Duplicates (TF-10). While the trial has ended, Merge, Skip,
/// Unmerge and Link open the paywall and write nothing. After an unlock the
/// same screen's Merge writes.
@MainActor
struct SoftLockMergeDuplicatesTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    enum MergeAction: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case merge, skip, unmerge
        var testDescription: String { rawValue }

        @MainActor
        func run(on viewModel: MergeDuplicatesViewModel) async -> Bool {
            switch self {
            case .merge:
                guard let id = viewModel.candidates.first?.id else { return false }
                return await viewModel.merge(candidateId: id)
            case .skip:
                guard let id = viewModel.candidates.first?.id else { return false }
                return await viewModel.skip(candidateId: id)
            case .unmerge:
                guard let id = viewModel.merged.first?.id else { return false }
                return await viewModel.unmerge(groupId: id)
            }
        }
    }

    /// A candidate pair (1, 2) and a merged pair (3, 4), all scheduled.
    private static func world() async throws -> MergeWorld {
        let world = try await MergeWorld()
        try await world.add(1, name: "Mom", phones: ["+14155550101"])
        try await world.add(2, name: "Mom", phones: ["+1 415 555 0101"])
        let face = try await world.add(3, name: "Dad", phones: ["+14155550303"])
        let mate = try await world.add(4, name: "Dad", phones: ["+14155550404"])
        _ = try await world.group(1, primary: face, memberIds: [face.id, mate.id])
        try await world.fixture.pass.runFull()
        return world
    }

    @Test("A locked Merge, Skip or Unmerge writes nothing and opens the paywall", arguments: MergeAction.allCases)
    func lockedMergeSkipUnmergeWriteNothingAndOpenThePaywall(action: MergeAction) async throws {
        let world = try await Self.world()
        let store = await lockedStore(.ended, now: Self.now).store
        let viewModel = world.viewModel(entitlement: store)
        await viewModel.load()
        #expect(viewModel.candidates.count == 1 && viewModel.merged.count == 1, "Setup: one of each.")
        let groupsBefore = try await world.groups.fetchAll()
        let cardsBefore = try await world.fixture.repositories.contacts.fetchAll()
        let writesBefore = await world.fixture.reminders.writeCount

        #expect(await action.run(on: viewModel) == false)

        #expect(store.isPaywallPresented)
        #expect(viewModel.isLocked)
        #expect(try await world.groups.fetchAll() == groupsBefore)
        #expect(try await world.fixture.repositories.contacts.fetchAll() == cardsBefore)
        #expect(try await world.groups.dismissedPairKeys().isEmpty)
        #expect(await world.fixture.reminders.writeCount == writesBefore)
        #expect(viewModel.candidates.count == 1 && viewModel.merged.count == 1)
        #expect(viewModel.alertMessage == nil)
    }

    @Test("Link opens its sheet only while unlocked")
    func lockedLinkDoesNotOpenTheSheet() async throws {
        let world = try await Self.world()
        let locked = await lockedStore(.ended, now: Self.now).store
        let lockedViewModel = world.viewModel(entitlement: locked)

        lockedViewModel.openLinkSheet()

        #expect(!lockedViewModel.isLinkSheetPresented)
        #expect(locked.isPaywallPresented)

        let trial = await lockedStore(.trial, now: Self.now).store
        let trialViewModel = world.viewModel(entitlement: trial)
        trialViewModel.openLinkSheet()
        #expect(trialViewModel.isLinkSheetPresented)
        #expect(!trial.isPaywallPresented)
    }

    @Test("The Merge Duplicates factory passes the store, so a locked Merge writes nothing")
    func mergeDuplicatesFactoryPassesTheStore() async throws {
        let runtime = AppRuntime.makeMock(includeDuplicateFixture: true)
        let store = await lockedStore(.ended, now: MockRepositories.defaultNow).store
        let viewModel = RegardsTabRoot.makeMergeDuplicatesViewModel(runtime: runtime, entitlement: store)
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        let groupsBefore = try await runtime.environment.groups.fetchAll()

        #expect(await viewModel.merge(candidateId: candidate.id) == false)

        #expect(try await runtime.environment.groups.fetchAll() == groupsBefore)
        #expect(store.isPaywallPresented)
    }

    @Test("After buying the unlock, the same screen's Merge writes")
    func mergeWorksAfterUnlock() async throws {
        let world = try await Self.world()
        let store = await lockedStore(.ended, now: Self.now).store
        let viewModel = world.viewModel(entitlement: store)
        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        #expect(await viewModel.merge(candidateId: candidate.id) == false)

        #expect(await store.purchase(BillingProductID.lifetime) == .purchased)
        #expect(await viewModel.merge(candidateId: candidate.id))

        #expect(viewModel.merged.count == 2)
        #expect(viewModel.candidates.isEmpty)
    }
}
