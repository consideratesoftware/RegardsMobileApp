import Foundation
import GRDB
import Testing
@testable import Regards

/// `InteractionLogging` is the shared two-repository write behind "Caught up"
/// and "Log other channel…" (ARCHITECTURE.md §14 PR22, R11/R46). These tests
/// pin exactly what it touches — `InteractionLog` + `Contact.lastInteractedAt`
/// — and, just as importantly, what it never touches: `ScheduledReminder`
/// stays exclusively `SchedulingPass`'s job (decision #36), so this suite
/// never constructs a `ReminderRepository` at all.
struct InteractionLoggingTests {

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func contact(
        id: UUID = UUID(),
        preferredChannel: Channel = .whatsapp,
        lastInteractedAt: Date? = nil
    ) -> Contact {
        Contact(
            id: id,
            systemContactRef: "sys-\(id.uuidString)",
            displayName: "Leia Organa",
            tracked: true,
            cadenceDays: 14,
            preferredChannel: preferredChannel,
            preferredChannelValue: "+14155550140",
            lastInteractedAt: lastInteractedAt
        )
    }

    @Test("Caught up logs .reminderCaughtUp against the contact's preferred channel")
    func markCaughtUpLogsPreferredChannel() async throws {
        let contact = Self.contact(preferredChannel: .signal, lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        let updated = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)

        #expect(updated.lastInteractedAt == Self.now)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == Self.now)

        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].contactId == contact.id)
        #expect(logs[0].source == .reminderCaughtUp)
        #expect(logs[0].channel == .signal)
        #expect(logs[0].occurredAt == Self.now)
    }

    @Test("Log other logs .manual against the chosen channel, not the preferred one")
    func logOtherLogsChosenChannel() async throws {
        let contact = Self.contact(preferredChannel: .whatsapp, lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        let updated = try await logging.logOther(contactId: contact.id, channel: .email, at: Self.now)

        #expect(updated.lastInteractedAt == Self.now)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .manual)
        #expect(logs[0].channel == .email)
    }

    /// `Channel.allCases`-parametric (nit, staged review round 10):
    /// `logOtherLogsChosenChannel` above proves the mechanism once, against
    /// `.email` — this proves every channel `LogOtherChannelSheet` actually
    /// offers a button for round-trips through the same write path, not
    /// just the one the earlier test happened to pick.
    @Test("Log other logs the exact channel picked, for every channel", arguments: Channel.allCases)
    func logOtherLogsEveryChannel(channel: Channel) async throws {
        let contact = Self.contact(preferredChannel: .whatsapp, lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        let updated = try await logging.logOther(contactId: contact.id, channel: channel, at: Self.now)

        #expect(updated.lastInteractedAt == Self.now)
        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .manual)
        #expect(logs[0].channel == channel)
    }

    @Test("A later action moves lastInteractedAt forward")
    func markCaughtUpMovesLastInteractedAtForward() async throws {
        let earlier = Self.now.addingTimeInterval(-30 * 86_400)
        let contact = Self.contact(lastInteractedAt: earlier)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        let updated = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)

        #expect(updated.lastInteractedAt == Self.now)
        #expect(updated.lastInteractedAt != earlier)
    }

    @Test("An unknown contact throws notFound and logs nothing")
    func unknownContactThrowsAndLogsNothing() async throws {
        let contacts = StubContactRepository([])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.markCaughtUp(contactId: UUID(), at: Self.now)
            Issue.record("Expected DataError.notFound")
        } catch DataError.notFound {
            // expected
        }

        let logs = await interactions.appendedLogs()
        #expect(logs.isEmpty)
    }

    @Test("A failing interaction write leaves the contact untouched")
    func failingInteractionWriteLeavesContactUntouched() async throws {
        let contact = Self.contact(lastInteractedAt: nil)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository.failing()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)
            Issue.record("Expected RepositoryFakeFailure")
        } catch is RepositoryFakeFailure {
            // expected
        }

        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == nil)
    }

    /// A notification's Caught up can outlive the contact's tracking, so it
    /// asks `markCaughtUp` to check `isCadenceEligible` on the read the writes
    /// use. The refusal comes before `append`, so nothing is logged.
    enum Ineligible: String, CaseIterable, Sendable {
        case untracked, noCadence, zeroCadence, archived, missing
    }

    @Test(
        "requireCadenceEligible refuses an ineligible or missing contact before any write",
        arguments: Ineligible.allCases
    )
    func requireCadenceEligibleRefusesBeforeAnyWrite(kind: Ineligible) async throws {
        var contact = Self.contact(lastInteractedAt: nil)
        switch kind {
        case .untracked: contact.tracked = false
        case .noCadence: contact.cadenceDays = nil
        case .zeroCadence: contact.cadenceDays = 0
        case .archived: contact.archivedAt = Self.now
        case .missing: break
        }
        let contacts = StubContactRepository(kind == .missing ? [] : [contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        await #expect(throws: InteractionLogging.NotCadenceEligible.self) {
            try await logging.markCaughtUp(contactId: contact.id, at: Self.now, requireCadenceEligible: true)
        }

        #expect(await interactions.appendedLogs().isEmpty)
        let stored = try await contacts.fetchAll().first
        #expect(stored?.lastInteractedAt == nil)
    }

    @Test("Without requireCadenceEligible an untracked contact is still logged")
    func markCaughtUpWithoutTheFlagLogsAnUntrackedContact() async throws {
        var contact = Self.contact(lastInteractedAt: nil)
        contact.tracked = false
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        try await logging.markCaughtUp(contactId: contact.id, at: Self.now)

        #expect(await interactions.appendedLogs().count == 1)
    }

    /// The reverse of the test above: `append` succeeds, then `upsert`
    /// fails. Pins the documented failure mode on `record(...)` — the log
    /// entry is left persisted with no matching `lastInteractedAt` move,
    /// not rolled back.
    @Test("A failing contact write after a successful interaction write leaves the log persisted")
    func failingContactWriteLeavesLogPersisted() async throws {
        let contact = Self.contact(lastInteractedAt: nil)
        let contacts = StubContactRepository.failingUpsert([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)
            Issue.record("Expected RepositoryFakeFailure")
        } catch is RepositoryFakeFailure {
            // expected
        }

        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == nil)
    }

    /// The archived-or-deleted-between-fetch-and-write race `record()`'s
    /// `guard matched else { throw DataError.notFound }` exists to catch
    /// (staged review round 6): the `fetch` at the top of `markCaughtUp`
    /// finds the contact, but by the time `updateLastInteractedAt` runs the
    /// row is gone — a concurrent `ContactsReconciler` archive, or another
    /// screen's delete — and the field-scoped write matches no row (`false`,
    /// not a thrown error). Distinct from `failingContactWriteLeavesLogPersisted`
    /// above: that test's write throws; this one's write returns cleanly
    /// with "nothing matched," which `record()` has to notice on its own
    /// rather than relying on a caught exception. The interaction log write
    /// already landed by then, so — same documented drift as `record()`'s
    /// own doc comment describes for "append succeeds, then the move
    /// throws" — it's provably left persisted even though the call as a
    /// whole throws.
    @Test("A contact removed between fetch and write throws notFound but leaves the log persisted")
    func removedBetweenFetchAndWriteThrowsButLeavesLogPersisted() async throws {
        let contact = Self.contact(lastInteractedAt: nil)
        let contacts = StubContactRepository.missingUpdateLastInteractedAt([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)
            Issue.record("Expected DataError.notFound")
        } catch DataError.notFound {
            // expected
        }

        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == nil)
    }

    /// The orphan-log-row bug this pins (staged review round 9): before this
    /// round, `record()` appended the `InteractionLog` row before
    /// `updateLastInteractedAt`'s own archived-contact rejection (round 8)
    /// ever ran, so every attempt against an already-archived contact left a
    /// real log entry behind with no compensation — and no retry cleaned it
    /// up, since each retry would just append another one. `markCaughtUp`
    /// now checks `contact.isActive` before either write runs, so an
    /// archived contact never reaches `record()` at all. Distinct from
    /// `removedBetweenFetchAndWriteThrowsButLeavesLogPersisted` above: that
    /// test's contact is still active at fetch time and only the write
    /// later finds nothing to match (a real, if narrower, remaining race —
    /// see `record()`'s own doc comment); this contact is already archived
    /// at the point `markCaughtUp` itself runs.
    @Test("Caught up on an archived contact throws notFound and leaves no orphan log row")
    func markCaughtUpOnArchivedContactLeavesNoOrphanLog() async throws {
        var contact = Self.contact(lastInteractedAt: nil)
        contact.archivedAt = Self.now.addingTimeInterval(-3_600)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)
            Issue.record("Expected DataError.notFound")
        } catch DataError.notFound {
            // expected
        }

        #expect(await interactions.appendedLogs().isEmpty)
        let stored = try #require(await contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == nil)
    }

    /// Same shape as `markCaughtUpOnArchivedContactLeavesNoOrphanLog`, driven
    /// through `logOther` instead — the shared `contact.isActive` guard
    /// needs its own proof on this call site too, not an assumption that
    /// `markCaughtUp`'s coverage carries over.
    @Test("Log other on an archived contact throws notFound and leaves no orphan log row")
    func logOtherOnArchivedContactLeavesNoOrphanLog() async throws {
        var contact = Self.contact(lastInteractedAt: nil)
        contact.archivedAt = Self.now.addingTimeInterval(-3_600)
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        do {
            _ = try await logging.logOther(contactId: contact.id, channel: .email, at: Self.now)
            Issue.record("Expected DataError.notFound")
        } catch DataError.notFound {
            // expected
        }

        #expect(await interactions.appendedLogs().isEmpty)
    }
    /// Staged review round 13, coverage gap: `failingContactWriteLeavesLogPersisted`
    /// above proves the same drift, but only across `StubContactRepository`
    /// /`StubInteractionRepository` fakes — two in-memory doubles that agree
    /// with each other by construction. Nothing proved `record(...)`'s two
    /// operations sequence the same way against the real backend, where the
    /// append is a genuine `INSERT` into `InteractionLog` and the move is a
    /// genuine `UPDATE Contact`, in separate writes with no enclosing
    /// transaction.
    ///
    /// The fault is real SQLite, not a thrown sentinel: a `BEFORE UPDATE`
    /// trigger that aborts. Reads keep working (so the `markCaughtUp` fetch
    /// still finds the contact and the assertions below can still read
    /// both tables), and only the update fails — exactly the shape this
    /// path documents. Confirms the consequence on the real backend: the
    /// log row is committed and stays, `lastInteractedAt` never moves, and
    /// nothing rolls the append back.
    @Test("Against real GRDB, a failing lastInteractedAt update still leaves the interaction log persisted")
    func grdbFailingContactUpdateLeavesLogPersisted() async throws {
        let dbQueue = try DatabaseFactory.makeInMemoryDatabase()
        let repositories = GRDBRepositories(dbQueue: dbQueue)
        let contact = Self.contact(lastInteractedAt: nil)
        try await repositories.contacts.upsert(contact)

        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER blockContactUpdate BEFORE UPDATE ON Contact
                BEGIN SELECT RAISE(ABORT, 'contact update blocked'); END;
                """)
        }

        let logging = InteractionLogging(
            contacts: repositories.contacts,
            interactions: repositories.interactions
        )
        await #expect(throws: (any Error).self) {
            _ = try await logging.markCaughtUp(contactId: contact.id, at: Self.now)
        }

        let logs = try await repositories.interactions.fetchRecent(forContact: contact.id, limit: 10)
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderCaughtUp)
        let stored = try #require(try await repositories.contacts.fetch(id: contact.id))
        #expect(stored.lastInteractedAt == nil)
    }

    @Test("Log other writes the given source")
    func logOtherWritesTheGivenSource() async throws {
        let contact = Self.contact()
        let contacts = StubContactRepository([contact])
        let interactions = StubInteractionRepository()
        let logging = InteractionLogging(contacts: contacts, interactions: interactions)

        try await logging.logOther(contactId: contact.id, channel: .signal, at: Self.now, source: .reminderTap)

        let logs = await interactions.appendedLogs()
        #expect(logs.count == 1)
        #expect(logs[0].source == .reminderTap)
        #expect(logs[0].channel == .signal)
    }
}
