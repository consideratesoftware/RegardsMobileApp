import Foundation
import Testing
@testable import Regards

/// The pure notification planner (TF-07e slice 4, §9 contract 5, §11 item 7): grouping, copy, the
/// whole-second floor and the cap order. No pass, no store.
struct SchedulingPassNotificationPlannerTests {
    static let slot = Date(timeIntervalSince1970: 1_781_200_800)

    static func cadenceRow(_ number: Int, at date: Date = slot) throws -> ScheduledReminder {
        let contactId = try contractUUID(7_200 + number)
        return ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contactId, kind: .cadence), contactId: contactId,
            kind: .cadence, scheduledFor: date, osNotificationId: "contact-\(contactId.uuidString)-cadence")
    }

    static func occasionRow(
        _ number: Int, kind: ReminderKind, label: String? = nil, at date: Date = slot
    ) throws -> ScheduledReminder {
        let contactId = try contractUUID(7_200 + number)
        return ScheduledReminder(
            id: SchedulingPass.reminderID(contactId: contactId, kind: kind), contactId: contactId, kind: kind,
            occasionDate: "06-12", occasionLabel: label, scheduledFor: date,
            osNotificationId: "contact-\(contactId.uuidString)-\(kind.rawValue)")
    }

    /// Given out of order, so the test shows the planner sorts by display name.
    static let castNames = ["Shmi Skywalker", "Padmé Amidala", "Leia Organa", "Yoda", "Luke Skywalker"]

    static let digestBodies: [Int: String] = [
        2: "Padmé Amidala and Shmi Skywalker are overdue.",
        3: "Leia Organa, Padmé Amidala, and Shmi Skywalker are overdue.",
        4: "Leia Organa, Padmé Amidala, Shmi Skywalker, and 1 more are overdue.",
        5: "Leia Organa, Luke Skywalker, Padmé Amidala, and 2 more are overdue.",
    ]

    @Test("A digest names at most 3 people, sorted by name", arguments: [2, 3, 4, 5])
    func digestBodyNamesAtMost3(count: Int) throws {
        let rows = try (1...count).map { try Self.cadenceRow($0) }
        let names = Dictionary(uniqueKeysWithValues: zip(rows.map(\.contactId), Self.castNames))

        let requests = SchedulingPass.notificationRequests(for: rows, names: names)

        #expect(requests == [ReminderNotificationRequest(
            identifier: "digest-1781200800", title: "", body: try #require(Self.digestBodies[count]),
            fireDate: Self.slot, kind: .digest)])
    }

    enum OccasionCopy: String, CaseIterable, Sendable {
        case birthday
        case anniversary
        case customWithLabel
        case customWithoutLabel

        var kind: ReminderKind {
            switch self {
            case .birthday: .birthday
            case .anniversary: .anniversary
            case .customWithLabel, .customWithoutLabel: .customOccasion
            }
        }

        var label: String? { self == .customWithLabel ? "Graduation" : nil }

        var body: String {
            switch self {
            case .birthday: "🎂 It's Leia Organa's birthday today."
            case .anniversary: "It's Leia Organa's anniversary today."
            case .customWithLabel: "Graduation today: Leia Organa."
            case .customWithoutLabel: "Occasion today: Leia Organa."
            }
        }
    }

    @Test("Occasion bodies follow the owner copy", arguments: OccasionCopy.allCases)
    func occasionBodies(kind copy: OccasionCopy) throws {
        let row = try Self.occasionRow(1, kind: copy.kind, label: copy.label)

        let requests = SchedulingPass.notificationRequests(for: [row], names: [row.contactId: "Leia Organa"])

        #expect(requests == [ReminderNotificationRequest(
            identifier: row.osNotificationId, title: "", body: copy.body, fireDate: Self.slot,
            kind: .occasion(contactId: row.contactId))])
    }

    /// The center stores whole seconds, so a planned request matches its pending copy exactly.
    @Test("The planner floors fire dates to the whole second")
    func plannerFloorsFireDatesToTheWholeSecond() throws {
        let row = try Self.cadenceRow(1, at: Self.slot.addingTimeInterval(0.4))

        let request = try #require(
            SchedulingPass.notificationRequests(for: [row], names: [row.contactId: "Leia Organa"]).first)

        #expect(request.fireDate == Self.slot)
        let built = UserNotificationsAdapter.makeRequest(request, now: Self.slot.addingTimeInterval(-10))
        #expect(UserNotificationsAdapter.decode(built) == request)
    }

    @Test("The planner drops a row whose contact has no name")
    func plannerDropsARowWithNoName() throws {
        let named = try Self.cadenceRow(1)
        let unnamed = try Self.cadenceRow(2)

        let requests = SchedulingPass.notificationRequests(for: [named, unnamed], names: [named.contactId: "Leia"])

        #expect(requests.map(\.identifier) == [named.osNotificationId])
    }

    /// 61 occasion requests, 2 of them at the 60th instant: the nearest 60 by (fire date, identifier) keep
    /// the lower identifier.
    @Test("The cap breaks a tie on the identifier")
    func capTieBreaksOnIdentifier() throws {
        var rows = try (1...59).map {
            try Self.occasionRow($0, kind: .birthday, at: Self.slot.addingTimeInterval(Double($0) * 86_400))
        }
        let tieDate = Self.slot.addingTimeInterval(60 * 86_400)
        let higher = try Self.occasionRow(61, kind: .birthday, at: tieDate)
        let lower = try Self.occasionRow(60, kind: .birthday, at: tieDate)
        rows += [higher, lower]
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0.contactId, "Name") })

        let kept = SchedulingPass.notificationRequests(for: rows, names: names)
            .prefix(SchedulingPass.pendingRequestBudget)

        #expect(kept.count == 60)
        #expect(kept.last?.identifier == lower.osNotificationId)
        #expect(!kept.contains { $0.identifier == higher.osNotificationId })
    }
}
