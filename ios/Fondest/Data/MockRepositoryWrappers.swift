import Foundation

// MARK: - Protocol wrappers

struct MockContactRepository: ContactRepository {
    let store: MockStore
    func fetchAll() async throws -> [Contact] { await store.allContacts() }
    func fetchTracked() async throws -> [Contact] { await store.tracked() }
    func fetch(id: UUID) async throws -> Contact? { await store.contact(id: id) }
    func fetchMembers(ofGroup groupId: UUID) async throws -> [Contact] {
        await store.membersOfGroup(groupId)
    }
    func upsert(_ contact: Contact) async throws { try await store.upsertContact(contact) }
    func archive(id: UUID, at: Date) async throws { await store.archiveContact(id: id, at: at) }
    func observeTracked() async -> AsyncStream<[Contact]> { await store.observeTracked() }

    /// Overrides the protocol's default (fetch + apply + upsert) with the
    /// real field-scoped mock write, for parity with `GRDBContactRepository`.
    func updateReconciledFields(id: UUID, fields: ReconciledContactFields) async throws {
        await store.updateReconciledFields(id: id, fields: fields)
    }

    /// Overrides the protocol's default the same way, for the same reason —
    /// see `updateReconciledFields` immediately above.
    @discardableResult
    func updateLastInteractedAt(id: UUID, at date: Date) async throws -> Bool {
        await store.updateLastInteractedAt(id: id, at: date)
    }

    /// Overrides the protocol's default the same way, for the same reason.
    @discardableResult
    func updateReminderWindowOverride(id: UUID, window: ReminderWindow?) async throws -> Bool {
        try await store.updateReminderWindowOverride(id: id, window: window)
    }

    /// Overrides the protocol's default the same way, for the same reason.
    @discardableResult
    func updateTracking(id: UUID, cadenceDays: Int?) async throws -> Bool {
        try await store.updateTracking(id: id, cadenceDays: cadenceDays)
    }

    /// Overrides the protocol's default the same way, for the same reason.
    @discardableResult
    func updatePreferredChannel(id: UUID, expected: Channel, channel: Channel, value: String) async throws -> Bool {
        await store.writePreferredChannel(id: id, expected: expected, channel: channel, value: value, chosen: nil)
    }

    /// Overrides the protocol's default the same way, for the same reason.
    @discardableResult
    func choosePreferredChannel(id: UUID, channel: Channel, value: String, chosen: Bool) async throws -> Bool {
        await store.writePreferredChannel(id: id, expected: nil, channel: channel, value: value, chosen: chosen)
    }

    /// Overrides the protocol's default (which reports zero corruption for
    /// any in-memory backend) so the `FONDEST_UI_TEST_SEED_CORRUPT_ROW`
    /// fixture can make the All Contacts corruption banner reachable.
    func fetchAllWithDiagnostics() async throws -> ContactFetchReport {
        ContactFetchReport(contacts: await store.allContacts(), corrupted: await store.corruptionDiagnosticsList())
    }
}

struct MockContactGroupRepository: ContactGroupRepository {
    let store: MockStore
    func fetchAll() async throws -> [ContactGroup] { await store.allGroups() }
    func fetch(id: UUID) async throws -> ContactGroup? { await store.group(id: id) }
    func upsert(_ group: ContactGroup) async throws { try await store.upsertGroup(group) }
    func delete(id: UUID) async throws { await store.deleteGroup(id: id) }
    func merge(_ group: ContactGroup, memberIds: [UUID]) async throws {
        try await store.merge(group, memberIds: memberIds)
    }
    func dismissedPairKeys() async throws -> Set<String> { await store.dismissedPairKeys() }
    func dismissPair(_ pairKey: String, at date: Date) async throws { await store.dismissPair(pairKey, at: date) }
}

struct MockReminderRepository: ReminderRepository {
    let store: MockStore
    func fetchAllPending() async throws -> [ScheduledReminder] { await store.pendingReminders() }
    func fetchPending(forContact contactId: UUID) async throws -> [ScheduledReminder] {
        await store.pendingReminders(forContact: contactId)
    }
    func upsert(_ reminder: ScheduledReminder) async throws {
        try await store.upsertReminder(reminder)
    }
    func updateState(id: UUID, state: ReminderState) async throws {
        await store.updateReminderState(id: id, state: state)
    }
    @discardableResult
    func transitionState(id: UUID, from: ReminderState, to: ReminderState) async throws -> Bool {
        await store.transitionReminderState(id: id, from: from, to: to)
    }
    func delete(id: UUID) async throws { await store.deleteReminder(id: id) }
    func observeSchedule() async -> AsyncStream<ScheduleSnapshot> { await store.observeSchedule() }
    func fetchSchedule() async throws -> ScheduleSnapshot { await store.scheduleSnapshot() }
}

struct MockInteractionRepository: InteractionRepository {
    let store: MockStore
    func fetchRecent(forContact contactId: UUID, limit: Int) async throws -> [InteractionLog] {
        await store.recentInteractions(forContact: contactId, limit: limit)
    }
    func append(_ log: InteractionLog) async throws { try await store.appendInteraction(log) }
}

struct MockReminderWindowRepository: ReminderWindowRepository {
    let store: MockStore
    func fetchGlobal() async throws -> ReminderWindow { try await store.getWindow() }
    func saveGlobal(_ window: ReminderWindow) async throws { try await store.setWindow(window) }
}

struct MockUserProfileRepository: UserProfileRepository {
    let store: MockStore
    func fetch() async throws -> UserProfile { await store.getProfile() }
    func save(_ profile: UserProfile) async throws { await store.setProfile(profile) }
}
