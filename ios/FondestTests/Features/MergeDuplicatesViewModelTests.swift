import Foundation
import Testing
@testable import Fondest

private actor MergeDuplicatesTestContactRepository: ContactRepository {
    enum Step: Sendable {
        case success([Contact])
        case failure
    }

    enum TestError: Error {
        case unavailable
    }

    private var steps: [Step]
    private var requests = 0

    init(steps: [Step]) {
        self.steps = steps
    }

    func fetchAll() async throws -> [Contact] {
        try await fetchTracked()
    }

    func fetchTracked() async throws -> [Contact] {
        requests += 1
        guard !steps.isEmpty else { return [] }
        switch steps.removeFirst() {
        case let .success(contacts):
            return contacts
        case .failure:
            throw TestError.unavailable
        }
    }

    func requestCount() -> Int {
        requests
    }

    func fetch(id: UUID) async throws -> Contact? { nil }

    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] { [] }

    func upsert(_ contact: Contact) async throws {}

    func archive(id: UUID, at: Date) async throws {}
}

/// A group repository that forwards to a real one, whose writes throw while
/// `failsWrites` is on, and whose `fetchAll` throws while `failsReads` is on.
actor ScriptedGroupRepository: ContactGroupRepository {
    private let wrapped: any ContactGroupRepository
    private var failsWrites = false
    private var failsReads = false

    init(_ wrapped: any ContactGroupRepository) {
        self.wrapped = wrapped
    }

    func setFailsWrites(_ fails: Bool) { failsWrites = fails }
    func setFailsReads(_ fails: Bool) { failsReads = fails }

    func fetchAll() async throws -> [ContactGroup] {
        if failsReads { throw RepositoryFakeFailure() }
        return try await wrapped.fetchAll()
    }
    func fetch(id: UUID) async throws -> ContactGroup? { try await wrapped.fetch(id: id) }
    func dismissedPairKeys() async throws -> Set<String> { try await wrapped.dismissedPairKeys() }

    func upsert(_ group: ContactGroup) async throws {
        if failsWrites { throw RepositoryFakeFailure() }
        try await wrapped.upsert(group)
    }

    func delete(id: UUID) async throws {
        if failsWrites { throw RepositoryFakeFailure() }
        try await wrapped.delete(id: id)
    }

    func merge(_ group: ContactGroup, memberIds: [UUID]) async throws {
        if failsWrites { throw RepositoryFakeFailure() }
        try await wrapped.merge(group, memberIds: memberIds)
    }

    func dismissPair(_ pairKey: String, at date: Date) async throws {
        if failsWrites { throw RepositoryFakeFailure() }
        try await wrapped.dismissPair(pairKey, at: date)
    }
}

/// A GRDB `PassFixture` with Merge Duplicates over it (TF-10). Cards are
/// overdue: cadence 7, last interaction 2026-05-01, now 2026-06-10.
struct MergeWorld {
    let fixture: PassFixture
    let groups: ScriptedGroupRepository

    init(failUpsertsForContact: UUID? = nil) async throws {
        fixture = try await PassFixture(backend: .grdb, failUpsertsForContact: failUpsertsForContact)
        groups = ScriptedGroupRepository(fixture.repositories.groups)
    }

    @MainActor
    func viewModel(
        entitlement: EntitlementStore? = nil,
        announce: @escaping @MainActor (String) -> Void = { _ in }
    ) -> MergeDuplicatesViewModel {
        let clock = fixture.clock
        return MergeDuplicatesViewModel(
            contacts: fixture.repositories.contacts, groups: groups, scheduler: fixture.pass,
            entitlement: entitlement, clock: { clock.now() }, announce: announce
        )
    }

    static func id(_ number: Int) throws -> UUID { try contractUUID(8_000 + number) }

    @discardableResult
    func add(
        _ number: Int, name: String, phones: [String] = [], emails: [String] = [],
        tracked: Bool = true, groupId: UUID? = nil
    ) async throws -> Contact {
        let card = Contact(
            id: try Self.id(number), systemContactRef: "merge-\(number)", displayName: name,
            tracked: tracked, cadenceDays: tracked ? 7 : nil, preferredChannel: .sms,
            preferredChannelValue: phones.first ?? "", phoneNumbers: phones, emailAddresses: emails,
            lastInteractedAt: PassFixture.at("2026-05-01 10:00"), contactGroupId: groupId,
            createdAt: PassFixture.at("2026-01-01 10:00")
        )
        try await fixture.repositories.contacts.upsert(card)
        return card
    }

    /// Groups `memberIds` under `primary` directly, with no pass.
    func group(_ number: Int, primary: Contact, memberIds: [UUID]) async throws -> ContactGroup {
        let group = ContactGroup(
            id: try contractUUID(8_900 + number), displayName: primary.displayName, primaryContactId: primary.id,
            createdAt: PassFixture.at("2026-01-01 10:00"), createdBy: .suggestionAccepted
        )
        try await fixture.repositories.groups.merge(group, memberIds: memberIds)
        return group
    }

    func card(_ id: UUID) async throws -> Contact? {
        try await fixture.repositories.contacts.fetch(id: id)
    }
}

@MainActor
struct MergeDuplicatesViewModelTests {
    // MARK: - Fixtures

    private static let duplicateContacts = [
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            systemContactRef: "merge-test-a",
            displayName: "Luke Skywalker",
            preferredChannel: .signal,
            preferredChannelValue: "+14155550198"
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            systemContactRef: "merge-test-b",
            displayName: "Luke Skywalker",
            preferredChannel: .signal,
            preferredChannelValue: "+1 415 555 0198"
        ),
    ]

    private static let classificationContacts = [
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
            systemContactRef: "merge-phone-a",
            displayName: "Phone Alpha",
            preferredChannel: .signal,
            preferredChannelValue: "+14155550101"
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
            systemContactRef: "merge-phone-b",
            displayName: "Phone Beta",
            preferredChannel: .phoneCall,
            preferredChannelValue: "+1 415 555 0101"
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000013")!,
            systemContactRef: "merge-email-a",
            displayName: "Email Alpha",
            preferredChannel: .email,
            preferredChannelValue: "shared@example.com"
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000014")!,
            systemContactRef: "merge-email-b",
            displayName: "Email Beta",
            preferredChannel: .email,
            preferredChannelValue: "SHARED@example.com"
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000015")!,
            systemContactRef: "merge-name-a",
            displayName: "Name Only Match",
            preferredChannel: .phoneCall,
            preferredChannelValue: ""
        ),
        Contact(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000016")!,
            systemContactRef: "merge-name-b",
            displayName: "Name Only Match",
            preferredChannel: .email,
            preferredChannelValue: ""
        ),
    ]

    /// A view model over a scripted contact list, with an empty group store.
    private func stubViewModel(_ steps: [MergeDuplicatesTestContactRepository.Step]) async throws
        -> (MergeDuplicatesViewModel, MergeDuplicatesTestContactRepository) {
        let repository = MergeDuplicatesTestContactRepository(steps: steps)
        let fixture = try await PassFixture(backend: .grdb)
        let viewModel = MergeDuplicatesViewModel(
            contacts: repository, groups: fixture.repositories.groups, scheduler: fixture.pass
        )
        return (viewModel, repository)
    }

    // MARK: - Candidate mapping and mutations

    @Test("Load classifies candidate values and shows each card's cadence")
    func loadClassifiesCandidatesAndShowsCadence() async throws {
        var tracked = Self.classificationContacts
        tracked[0].tracked = true
        tracked[0].cadenceDays = 14
        let (viewModel, _) = try await stubViewModel([.success(tracked)])

        await viewModel.load()

        let high = viewModel.candidates.first { $0.confidence == .high }
        let medium = viewModel.candidates.first { $0.confidence == .medium }
        let low = viewModel.candidates.first { $0.confidence == .low }
        #expect(viewModel.candidates.count == 3)
        #expect(high?.a.phone != nil)
        #expect(high?.b.phone != nil)
        #expect(high?.a.email == nil)
        #expect(high?.a.cadenceText == "Every 2 weeks")
        #expect(high?.b.cadenceText == "Not tracked")
        #expect(medium?.a.email != nil)
        #expect(medium?.b.email != nil)
        #expect(medium?.a.phone == nil)
        #expect(low?.a.displayName == "Name Only Match")
        #expect(low?.a.phone == nil)
        #expect(low?.a.email == nil)
        #expect(viewModel.candidates.allSatisfy { !$0.isPicked })
    }

    /// R12. Before TF-10 the detector saw only `preferredChannelValue`, so a
    /// pair that shares only a second number was never a candidate.
    @Test("The detector sees every phone number and email address of a card")
    func detectorSeesEveryHandle() async throws {
        let world = try await MergeWorld()
        try await world.add(1, name: "Ada", phones: ["+14155550101", "+14155550199"])
        try await world.add(2, name: "Ada Lovelace", phones: ["+14155550222", "+1 415 555 0199"])
        try await world.add(3, name: "Bea", emails: ["bea@example.com"])
        try await world.add(
            4, name: "Bea Two", phones: ["+14155550333"], emails: ["other@example.com", "BEA@example.com"])
        let viewModel = world.viewModel()

        await viewModel.load()

        let phonePair = MergeDuplicatesViewModel.pairKey(try MergeWorld.id(1), try MergeWorld.id(2))
        let emailPair = MergeDuplicatesViewModel.pairKey(try MergeWorld.id(3), try MergeWorld.id(4))
        #expect(viewModel.candidates.first { $0.id == phonePair }?.confidence == .high)
        #expect(viewModel.candidates.first { $0.id == emailPair }?.confidence == .medium)
    }

    @Test("A primary choice updates only the matching candidate")
    func candidateMutationsUpdateMatchingState() async throws {
        let (viewModel, _) = try await stubViewModel([.success(Self.classificationContacts)])

        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        let untouchedID = viewModel.candidates.last?.id
        let untouchedBefore = viewModel.candidates.last

        viewModel.setPrimary(for: candidate.id, isA: false)

        #expect(viewModel.candidates.first { $0.id == candidate.id }?.primaryIsA == false)
        #expect(viewModel.candidates.first { $0.id == untouchedID } == untouchedBefore)
    }

    @Test("The default primary is the group's primary, else a tracked card, else card A")
    func defaultPrimaryPrefersFaceThenTracked() async throws {
        let world = try await MergeWorld()
        // 1 and 2: 2 is a group's primary, so B wins over a tracked A.
        let other = try await world.add(9, name: "Group mate", phones: ["+14155550909"], tracked: false)
        try await world.add(1, name: "Face pair", phones: ["+14155550101"])
        let face = try await world.add(2, name: "Face pair", phones: ["+14155550101"], tracked: false)
        _ = try await world.group(1, primary: face, memberIds: [face.id, other.id])
        // 3 and 4: only B is tracked.
        try await world.add(3, name: "Tracked pair", phones: ["+14155550303"], tracked: false)
        try await world.add(4, name: "Tracked pair", phones: ["+14155550303"])
        // 5 and 6: neither is tracked.
        try await world.add(5, name: "Plain pair", phones: ["+14155550505"], tracked: false)
        try await world.add(6, name: "Plain pair", phones: ["+14155550505"], tracked: false)
        let viewModel = world.viewModel()

        await viewModel.load()

        func primaryIsA(_ first: Int, _ second: Int) throws -> Bool? {
            let key = MergeDuplicatesViewModel.pairKey(try MergeWorld.id(first), try MergeWorld.id(second))
            return viewModel.candidates.first { $0.id == key }?.primaryIsA
        }
        #expect(try primaryIsA(1, 2) == false)
        #expect(try primaryIsA(3, 4) == false)
        #expect(try primaryIsA(5, 6) == true)
    }

    /// The primary Zed was archived (deleted in iOS Contacts). The pass hands the face to the
    /// earliest-created card, ties by id, which is Yan. Before the fix the row named the first card
    /// by name, Ann, as Primary, a card the pass doesn't use.
    @Test("A group whose primary was archived lists its fallback face first")
    func archivedPrimaryListsTheFallbackFaceFirst() async throws {
        let world = try await MergeWorld()
        let zed = try await world.add(1, name: "Zed")
        let yan = try await world.add(2, name: "Yan")
        let ann = try await world.add(3, name: "Ann")
        _ = try await world.group(1, primary: zed, memberIds: [zed.id, yan.id, ann.id])
        try await world.fixture.repositories.contacts.archive(id: zed.id, at: PassFixture.at("2026-06-01 10:00"))
        #expect(try await world.fixture.pass.currentGrouping().faceId(of: ann.id) == yan.id)
        let viewModel = world.viewModel()

        await viewModel.load()

        #expect(viewModel.merged.map(\.names) == [["Yan", "Ann"]])
    }

    @Test("Archived contacts are excluded from duplicate candidates")
    func archivedContactsAreExcluded() async throws {
        let active = Self.duplicateContacts[0]
        var archived = Self.duplicateContacts[1]
        archived.archivedAt = Date()
        let (viewModel, _) = try await stubViewModel([.success([active, archived])])

        await viewModel.load()

        #expect(viewModel.candidates.isEmpty)
    }

    @Test("Members of the same virtual group are excluded")
    func sameGroupContactsAreExcluded() async throws {
        let groupID = UUID()
        var groupedPrimary = Self.duplicateContacts[0]
        var groupedMember = Self.duplicateContacts[1]
        groupedPrimary.contactGroupId = groupID
        groupedMember.contactGroupId = groupID
        let (viewModel, _) = try await stubViewModel([.success([groupedPrimary, groupedMember])])

        await viewModel.load()

        #expect(viewModel.candidates.isEmpty)
    }

    @Test("One grouped contact remains eligible against an ungrouped duplicate")
    func asymmetricGroupMembershipRemainsEligible() async throws {
        var grouped = Self.duplicateContacts[0]
        grouped.contactGroupId = UUID()
        let (viewModel, _) = try await stubViewModel([.success([grouped, Self.duplicateContacts[1]])])

        await viewModel.load()

        #expect(viewModel.candidates.count == 1)
    }

    @Test("Contacts in different virtual groups remain eligible")
    func differentGroupContactsRemainEligible() async throws {
        var first = Self.duplicateContacts[0]
        var second = Self.duplicateContacts[1]
        first.contactGroupId = UUID()
        second.contactGroupId = UUID()
        let (viewModel, _) = try await stubViewModel([.success([first, second])])

        await viewModel.load()

        #expect(viewModel.candidates.count == 1)
    }

    // MARK: - Link two contacts

    @Test("Once a first card is picked, the link sheet hides the other cards of its group")
    func linkPickerHidesTheFirstPicksGroup() async throws {
        let world = try await MergeWorld()
        let primary = try await world.add(1, name: "Ann")
        let mate = try await world.add(2, name: "Ann Two")
        let alone = try await world.add(3, name: "Bob")
        _ = try await world.group(1, primary: primary, memberIds: [primary.id, mate.id])
        let viewModel = world.viewModel()
        await viewModel.load()

        #expect(viewModel.linkChoices(firstPick: nil, searchText: "").map(\.id) == [primary.id, mate.id, alone.id])
        #expect(viewModel.linkChoices(firstPick: primary.id, searchText: "").map(\.id) == [primary.id, alone.id])
        #expect(viewModel.linkChoices(firstPick: alone.id, searchText: "").map(\.id) == [primary.id, mate.id, alone.id])
        #expect(viewModel.linkChoices(firstPick: nil, searchText: " bo ").map(\.id) == [alone.id])
    }

    @Test("Link adds a picked card at the top, and its Merge writes a group made by the user")
    func manualLinkAddsAPickedCardThatMerges() async throws {
        let world = try await MergeWorld()
        try await world.add(1, name: "Dup", phones: ["+14155550101"])
        try await world.add(2, name: "Dup", phones: ["+14155550101"])
        let first = try await world.add(3, name: "Mum")
        let second = try await world.add(4, name: "Mother")
        let viewModel = world.viewModel()
        await viewModel.load()
        #expect(viewModel.candidates.count == 1, "Setup: the detector pairs only the 2 Dup cards.")

        viewModel.addPickedPair(second.id, first.id)

        let picked = try #require(viewModel.candidates.first)
        #expect(picked.isPicked)
        #expect(picked.id == MergeDuplicatesViewModel.pairKey(first.id, second.id))
        #expect(viewModel.candidates.count == 2)
        #expect(await viewModel.merge(candidateId: picked.id))
        let group = try #require(try await world.groups.fetchAll().first)
        #expect(group.createdBy == .user)
        #expect(try await world.card(first.id)?.contactGroupId == group.id)
        #expect(try await world.card(second.id)?.contactGroupId == group.id)
        #expect(viewModel.candidates.map(\.isPicked) == [false])
    }

    /// Records what the view model speaks.
    @MainActor
    final class Spoken {
        var lines: [String] = []
    }

    @Test("Link tells VoiceOver where the pair went, and a refused pair says so")
    func linkAnnouncesTheResult() async throws {
        let world = try await MergeWorld()
        let mum = try await world.add(1, name: "Mum")
        let mother = try await world.add(2, name: "Mother")
        let mate = try await world.add(3, name: "Mum Two")
        _ = try await world.group(1, primary: mum, memberIds: [mum.id, mate.id])
        let spoken = Spoken()
        let viewModel = world.viewModel(announce: { spoken.lines.append($0) })
        await viewModel.load()

        // Nothing is spoken while the sheet is still up: its dismissal
        // moves focus, which would flush the announcement.
        viewModel.addPickedPair(mother.id, mum.id)
        #expect(spoken.lines.isEmpty)
        viewModel.announcePendingLink()
        #expect(spoken.lines == ["Linked Mum and Mother. They're at the top of Suggestions."])
        // Spoken once. A later dismissal, such as Cancel, says nothing.
        viewModel.announcePendingLink()
        #expect(spoken.lines.count == 1)

        // A pair already in one group is refused, and the list is unchanged.
        let before = viewModel.candidates
        viewModel.addPickedPair(mum.id, mate.id)
        #expect(spoken.lines.count == 1)
        viewModel.announcePendingLink()
        #expect(spoken.lines.last == "Couldn't link these 2 cards. They may be merged already.")
        #expect(spoken.lines.count == 2)
        #expect(viewModel.candidates == before)
    }

    // MARK: - Loading lifecycle

    @Test("A repeated load preserves in-progress duplicate choices")
    func repeatedLoadPreservesChoices() async throws {
        let (viewModel, repository) = try await stubViewModel([.success(Self.duplicateContacts)])

        await viewModel.load()
        let candidate = try #require(viewModel.candidates.first)
        viewModel.setPrimary(for: candidate.id, isA: false)

        await viewModel.load()

        #expect(viewModel.candidates.first?.primaryIsA == false)
        let requestCount = await repository.requestCount()
        #expect(requestCount == 1)
    }

    @Test("A failed initial load can retry successfully")
    func failedInitialLoadCanRetry() async throws {
        let (viewModel, repository) = try await stubViewModel([.failure, .success(Self.duplicateContacts)])

        await viewModel.load()
        #expect(viewModel.loadState == .failed)
        #expect(viewModel.candidates.isEmpty)

        await viewModel.load()

        #expect(viewModel.loadState == .loaded)
        #expect(viewModel.candidates.count == 1)
        let requestCount = await repository.requestCount()
        #expect(requestCount == 2)
    }
}
