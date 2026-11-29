import Foundation
import Testing
@testable import Regards

/// Delete everything's erase under the pass lock (TF-15, §9a Lock).
struct SchedulingPassEraseTests {
    private actor BodyRecord {
        private(set) var sawTheRunsRow: Bool?
        func record(_ seen: Bool) { sawTheRunsRow = seen }
    }

    @Test(
        "Erase waits for a run in flight, and a run after it writes nothing",
        arguments: RepositoryContractBackend.allCases
    )
    func eraseWaitsForARunInFlight(backend: RepositoryContractBackend) async throws {
        let gate = AsyncGate()
        let fixture = try await PassFixture(backend: backend, upsertGate: gate)
        let contact = try await fixture.addContact(1)
        let record = BodyRecord()

        let run = Task { try await fixture.pass.runFull() }
        await gate.waitUntilArrived()
        let erase = Task {
            try await fixture.pass.erase {
                let seen = try await fixture.cadenceRow(contact) != nil
                await record.record(seen)
                try await fixture.repositories.data.eraseAll()
            }
        }
        // The run holds the lock while it is parked before its write.
        for _ in 0..<20 { await Task.yield() }
        #expect(await record.sawTheRunsRow == nil)

        await gate.open()
        try await run.value
        try await erase.value

        #expect(await record.sawTheRunsRow == true)
        #expect(try await fixture.repositories.reminders.fetchSchedule().reminders.isEmpty)
        let writes = await fixture.reminders.writeCount
        try await fixture.pass.runFull()
        #expect(await fixture.reminders.writeCount == writes)
        #expect(try await fixture.cadenceRow(contact) == nil)
    }
}
