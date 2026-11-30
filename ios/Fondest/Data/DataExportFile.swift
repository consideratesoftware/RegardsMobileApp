import Foundation

/// The one export file Export my data hands to the share sheet (TF-15). It
/// lives alone in `<root>/DataExport/`, and every removal names that folder by
/// its exact path. Nothing here logs the data or the path.
struct DataExportFile: Sendable {
    /// The app's temporary folder. Tests pass their own root.
    static let temporary = DataExportFile(root: FileManager.default.temporaryDirectory)

    let directory: URL

    init(root: URL) {
        directory = root.appendingPathComponent("DataExport", isDirectory: true)
    }

    /// Removes any earlier export, then writes `data-export-YYYY-MM-DD.json`
    /// (the local day of `date`) with complete file protection, so the file
    /// can't be read while the device is locked. Returns its URL.
    func write(_ data: Data, date: Date, timeZone: TimeZone = .current) throws -> URL {
        remove()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(Self.fileName(for: date, timeZone: timeZone))
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Removes the folder and the file in it. A missing folder is fine. Any
    /// other failure is logged by type only; the next write or iOS's own tmp
    /// cleanup removes the file.
    func remove() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            let errorType = String(describing: type(of: error))
            Self.log.error("removing the export folder failed: \(errorType, privacy: .public)")
        }
    }

    static func fileName(for date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "data-export-%04d-%02d-%02d.json", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private static let log = RegardsLogger.feature("DataExport")
}
