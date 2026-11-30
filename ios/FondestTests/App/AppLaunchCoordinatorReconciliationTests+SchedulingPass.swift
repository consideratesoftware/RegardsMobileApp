import Foundation
import Testing
@testable import Fondest

/// The scheduling pass after a Contacts store change (TF-07e, §9 triggers),
/// in an extension only to keep `AppLaunchCoordinatorReconciliationTests`
/// under `type_body_length`. Shares its `coordinator(...)` harness.
extension AppLaunchCoordinatorReconciliationTests {

    /// A change that lands while the coordinator has a runtime but is not
    /// `.ready` (here onboarding, in production a `retry()`) reconciles
    /// Contacts and nothing more; onboarding's completion runs its own pass.
    /// The due pending row is what a pass would touch: it would mark it fired.
    /// The observer takes one change at a time, so the second reconcile starts
    /// only after the first change's pass, had there been one, has finished.
    @Test("A store change before the app is ready reconciles Contacts without running the pass")
    func storeChangeBeforeReadyDoesNotRunThePass() async throws {
        let base = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        let reminders = CountingReminderRepository(base.reminders)
        let environment = AppEnvironment(
            contacts: base.contacts,
            groups: base.groups,
            reminders: reminders,
            interactions: base.interactions,
            window: base.window,
            profile: base.profile
        )
        // Onboarding is not complete, so `start()` stops there with a runtime.
        try await environment.profile.save(UserProfile(
            entitlementTier: .trial, entitlementRefreshedAt: now, trialStartedAt: now))
        let due = Contact(
            systemContactRef: "due-b", displayName: "Due", tracked: true, cadenceDays: 7,
            lastInteractedAt: now.addingTimeInterval(-86_400), createdAt: now.addingTimeInterval(-90 * 86_400))
        try await environment.contacts.upsert(due)
        let dueRow = ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: due.id, kind: .cadence),
            contactId: due.id,
            kind: .cadence,
            scheduledFor: now.addingTimeInterval(-3_600),
            osNotificationId: "contact-\(due.id.uuidString)-cadence")
        try await environment.reminders.upsert(dueRow)
        let source = MutableContactsSource(status: .notDetermined, contacts: [])
        let clock = MutableClock(now)
        let launch = coordinator(environment: environment, source: source, clock: clock.now, schedulerClock: clock.now)

        await launch.start()
        #expect(launch.phase == .onboarding)
        #expect(launch.runtime != nil)
        launch.beginObservingContactStoreChanges(dependencies: try #require(launch.dependencies))
        source.simulateChange()
        #expect(await eventuallyPumpingRunLoop { launch.reconciliationCount == 1 })
        source.simulateChange()
        #expect(await eventuallyPumpingRunLoop { launch.reconciliationCount == 2 })

        #expect(await reminders.transitions == 0)
        #expect(try await environment.reminders.fetchPending(forContact: due.id) == [dueRow])
    }

    /// TF-10. The reconcile archives a group's primary P, whose row fired yesterday for the group's
    /// cycle, and hands the face to M. The reconcile's cycle carry writes M's row fired for that cycle,
    /// so the launch pass doesn't notify again. Without the carry the pass gives M a new slot at or
    /// after now for the same cycle. The miss is seeded past the debounce floor, so the launch
    /// reconcile is the confirming one.
    @Test("A reconcile that archives a group's primary carries the fired cycle to the new face")
    func reconcileArchivingAGroupPrimaryCarriesTheFiredCycle() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        try await environment.profile.save(UserProfile(
            onboardingCompletedAt: now, entitlementTier: .trial, entitlementRefreshedAt: now, trialStartedAt: now))
        let last = now.addingTimeInterval(-20 * 86_400)
        let primary = Contact(
            systemContactRef: "gone-g", displayName: "Mom", tracked: true, cadenceDays: 14,
            lastInteractedAt: last, createdAt: now.addingTimeInterval(-90 * 86_400))
        let other = Contact(
            systemContactRef: "stay-g", displayName: "Mom", tracked: true, cadenceDays: 14,
            lastInteractedAt: last, createdAt: now.addingTimeInterval(-80 * 86_400))
        for card in [primary, other] { try await environment.contacts.upsert(card) }
        try await environment.groups.merge(
            ContactGroup(displayName: "Mom", primaryContactId: primary.id, createdAt: now),
            memberIds: [primary.id, other.id])
        let firedAt = now.addingTimeInterval(-86_400)
        try await environment.reminders.upsert(ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: primary.id, kind: .cadence),
            contactId: primary.id, kind: .cadence, scheduledFor: firedAt,
            osNotificationId: SchedulingPass.notificationId(contactId: primary.id, kind: .cadence),
            state: .fired, firedCycle: last.addingTimeInterval(14 * 86_400)))
        let store = MissingContactRefStore.ephemeral()
        try store.save([ContactRefHasher.hash("gone-g"): now.addingTimeInterval(-6 * 60)])
        let source = MutableContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "stay-g", givenName: "Mom", familyName: "",
                          phoneNumbers: [], emailAddresses: []),
        ])
        let clock = MutableClock(now)
        let launch = coordinator(
            environment: environment, source: source, clock: clock.now,
            schedulerClock: clock.now, missingContactRefStore: store)

        await launch.start()

        #expect(try await environment.contacts.fetch(id: primary.id)?.archivedAt != nil)
        let rows = try await environment.reminders.fetchSchedule().reminders
        let row = try #require(rows.first { $0.id == SchedulingPass.reminderID(contactId: other.id, kind: .cadence) })
        #expect(row.state == .fired)
        #expect(row.scheduledFor == firedAt)
        #expect(try await environment.reminders.fetchPending(forContact: other.id).isEmpty)
    }

    /// TF-12, R66. Every coordinator pass refreshes the occasion store first, so a birthday added in
    /// Contacts while the app was in the background is a row after the next foreground. Fails on old
    /// code: the store kept the launch read, and the pass wrote no row.
    @Test("A foreground refreshes occasions before the pass")
    func foregroundRefreshesOccasionsBeforeThePass() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        try await environment.profile.save(UserProfile(
            onboardingCompletedAt: now, entitlementTier: .trial, entitlementRefreshedAt: now, trialStartedAt: now))
        let contact = Contact(
            systemContactRef: "bday-a", displayName: "Leia Organa", tracked: true, cadenceDays: 30,
            lastInteractedAt: now.addingTimeInterval(-86_400), createdAt: now.addingTimeInterval(-90 * 86_400))
        try await environment.contacts.upsert(contact)
        let person = SystemContact(
            identifier: "bday-a", givenName: "Leia", familyName: "Organa", phoneNumbers: [], emailAddresses: [])
        let source = MutableContactsSource(status: .authorized, contacts: [person])
        let now = self.now
        let launch = AppLaunchCoordinator(dependencies: .init(
            makeRuntime: {
                let store = OccasionStore(contacts: source, calendar: nil, clock: { now })
                return try await AppRuntime.makeProduction(
                    environment: environment, clock: { now }, occasionStore: store)
            },
            contactsSource: source,
            clock: { now }))
        await launch.start()
        let birthdayID = SchedulingPass.reminderID(contactId: contact.id, kind: .birthday)
        #expect(try await environment.reminders.fetchSchedule().reminders.allSatisfy { $0.id != birthdayID })

        source.setContacts([SystemContact(
            identifier: "bday-a", givenName: "Leia", familyName: "Organa", phoneNumbers: [], emailAddresses: [],
            birthday: DateComponents(month: 6, day: 12))])
        await launch.handleSceneActivation()

        let row = try await environment.reminders.fetchSchedule().reminders.first { $0.id == birthdayID }
        #expect(row?.occasionDate == "06-12")
    }
}
