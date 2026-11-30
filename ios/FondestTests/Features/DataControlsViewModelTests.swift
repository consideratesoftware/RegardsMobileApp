import Foundation
import Testing
@testable import Fondest

/// TF-15: Settings' Your data card. Export writes one file under a
/// test-owned root and removes it when the sheet closes. Delete runs the
/// coordinator's erase once. The coordinator's side is covered by
/// `AppLaunchDeleteEverythingTests`; the rows by `ScreensAccessibilityTests+DataControls`.
@MainActor
struct DataControlsViewModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    let folder = DataExportFile(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("DataControlsViewModelTests-\(UUID().uuidString)", isDirectory: true))

    private struct FailingExport: AppDataRepository {
        func exportJSON(exportedAt: Date) async throws -> Data { throw RepositoryFakeFailure() }
        func eraseAll() async throws { throw RepositoryFakeFailure() }
    }

    /// Records each erase and each announcement.
    private final class Probe {
        var eraseCount = 0
        var messages: [String] = []
    }

    private func viewModel(
        data: any AppDataRepository = MockRepositories(now: Self.now).data,
        probe: Probe,
        erase: (@MainActor () async -> Bool)?
    ) -> DataControlsViewModel {
        let now = Self.now
        return DataControlsViewModel(
            data: data,
            folder: folder,
            clock: { now },
            erase: erase,
            announce: { probe.messages.append($0) }
        )
    }

    @Test("Export presents a JSON file, and finishing removes its folder")
    func exportPresentsAFileAndFinishRemovesIt() async throws {
        let probe = Probe()
        let model = viewModel(probe: probe, erase: nil)
        defer { folder.remove() }

        await model.export()

        let url = try #require(model.exportFile)
        #expect(url.deletingLastPathComponent().standardizedFileURL == folder.directory.standardizedFileURL)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(object?["tables"] is [String: Any])
        #expect(!model.isExporting)
        #expect(model.errorMessage == nil)

        model.finishExport()
        model.finishExport()

        #expect(model.exportFile == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.directory.path))
    }

    @Test("A failed export shows the message and leaves no file")
    func failedExportShowsTheMessageAndWritesNoFile() async {
        let probe = Probe()
        let model = viewModel(data: FailingExport(), probe: probe, erase: nil)

        await model.export()

        #expect(model.exportFile == nil)
        #expect(model.errorMessage == DataControlsViewModel.exportFailedMessage)
        #expect(!model.isExporting)
        #expect(!FileManager.default.fileExists(atPath: folder.directory.path))
    }

    @Test("Delete runs the erase once and announces once, even with a second tap while it runs")
    func deleteRunsEraseOnceAndAnnounces() async {
        let probe = Probe()
        let gate = AsyncGate()
        let model = viewModel(probe: probe) {
            probe.eraseCount += 1
            await gate.wait()
            return true
        }
        #expect(model.canDelete)

        let first = Task { await model.deleteEverything() }
        await gate.waitUntilArrived()
        #expect(model.isDeleting)
        await model.deleteEverything()
        #expect(probe.eraseCount == 1)

        await gate.open()
        await first.value

        #expect(probe.eraseCount == 1)
        #expect(probe.messages == [DataControlsViewModel.deletedMessage])
        #expect(!model.isDeleting)
        #expect(model.errorMessage == nil)
    }

    @Test("A failed delete shows the message and announces nothing")
    func failedDeleteShowsTheMessage() async {
        let probe = Probe()
        let model = viewModel(probe: probe) { false }

        await model.deleteEverything()

        #expect(model.errorMessage == DataControlsViewModel.deleteFailedMessage)
        #expect(probe.messages.isEmpty)
        #expect(!model.isDeleting)
    }

    @Test("No erase hides Delete everything, and a call does nothing")
    func noEraseHidesDelete() async {
        let probe = Probe()
        let model = viewModel(probe: probe, erase: nil)

        await model.deleteEverything()

        #expect(!model.canDelete)
        #expect(model.errorMessage == nil)
        #expect(probe.messages.isEmpty)
    }
}
