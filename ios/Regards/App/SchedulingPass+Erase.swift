import Foundation

// Delete everything's step under the pass lock (TF-15), split out of
// `SchedulingPass.swift` at the lint length limit.

extension SchedulingPass {
    /// Runs `body` (the database erase, then the OS notification removal)
    /// under the lock, so it waits for a run in flight to finish, and no run
    /// writes a row or a request between the 2. A run queued behind it reads
    /// the empty database and writes nothing. It reads no occasions, so it
    /// takes the lock without loading them.
    public func erase(_ body: @Sendable () async throws -> Void) async throws {
        await lock()
        defer { unlock() }
        try await body()
    }
}
