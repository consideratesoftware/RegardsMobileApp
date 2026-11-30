import Foundation
import Testing
@testable import Fondest

/// The export file's folder (TF-15): one protected file at a time, removed by
/// its exact path. Each test writes under its own temp root.
struct DataExportFileTests {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("DataExportFileTests-\(UUID().uuidString)", isDirectory: true)
    let utc = TimeZone(identifier: "UTC") ?? .gmt

    func contents(_ file: DataExportFile) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: file.directory.path).sorted()
    }

    @Test("A write makes one file with the bytes, the day's name and complete protection")
    func writeCreatesOneProtectedFile() throws {
        let file = DataExportFile(root: root)
        defer { file.remove() }
        let bytes = Data("{\"tables\":{}}".utf8)

        let url = try file.write(bytes, date: Date(timeIntervalSince1970: 1_800_000_000), timeZone: utc)

        #expect(url.lastPathComponent == "data-export-2027-01-15.json")
        #expect(try contents(file) == ["data-export-2027-01-15.json"])
        #expect(try Data(contentsOf: url) == bytes)
        #if !targetEnvironment(simulator)
        // Same caveat as `DatabaseMigratorTests`: the simulator accepts the
        // protection write but doesn't report it back, so only a device checks it.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.protectionKey] as? FileProtectionType == .complete)
        #endif
    }

    @Test("A second write leaves only the new file")
    func secondWriteLeavesOnlyTheNewFile() throws {
        let file = DataExportFile(root: root)
        defer { file.remove() }
        _ = try file.write(Data("old".utf8), date: Date(timeIntervalSince1970: 1_800_000_000), timeZone: utc)

        let url = try file.write(Data("new".utf8), date: Date(timeIntervalSince1970: 1_800_086_400), timeZone: utc)

        #expect(try contents(file) == ["data-export-2027-01-16.json"])
        #expect(try Data(contentsOf: url) == Data("new".utf8))
    }

    @Test("Remove deletes the folder, and a second remove is fine")
    func removeDeletesTheDirectoryAndIgnoresAbsence() throws {
        let file = DataExportFile(root: root)
        _ = try file.write(Data("x".utf8), date: Date(timeIntervalSince1970: 1_800_000_000), timeZone: utc)

        file.remove()
        file.remove()

        #expect(!FileManager.default.fileExists(atPath: file.directory.path))
        #expect(FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory.path))
    }
}
