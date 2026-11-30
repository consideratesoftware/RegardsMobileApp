import Foundation
import Observation
import SwiftUI

/// State behind Settings' "Your data" card (TF-15, ARCHITECTURE.md §10 item 7):
/// Export my data and Delete everything.
///
/// Lock exception: this takes no `EntitlementStore` and never calls
/// `allowsChange()`. A user can always take their data and remove it, locked
/// or not (owner brief 2026-11-28; §14 PR32 row).
///
/// The export is written to `DataExportFile` and handed to the share sheet.
/// The folder is removed by its exact path when the sheet closes. Nothing
/// here logs the data or the path; errors log their type only.
@Observable @MainActor
final class DataControlsViewModel {
    private(set) var isExporting = false
    private(set) var isDeleting = false
    /// The written export. Set, it presents the share sheet.
    var exportFile: URL?
    /// The failure to show in an alert. Cleared when the alert closes.
    var errorMessage: String?

    /// Delete everything shows only when there is an erase to run.
    var canDelete: Bool { erase != nil }

    static let exportFailedMessage = "Couldn't create the export. Try again."
    static let deleteFailedMessage = "Couldn't delete your data. Nothing was removed. Try again."
    static let deletedMessage = "All data deleted."

    private let data: any AppDataRepository
    private let folder: DataExportFile
    private let clock: @Sendable () -> Date
    /// The coordinator's `deleteEverything()`. True when the data is gone.
    /// Nil on the DEBUG mock launch, whose onboarding has nothing to run.
    private let erase: (@MainActor () async -> Bool)?
    private let announce: @MainActor (String) -> Void
    private static let log = FondestLogger.feature("DataControls")

    init(
        data: any AppDataRepository,
        folder: DataExportFile = .temporary,
        clock: @escaping @Sendable () -> Date,
        erase: (@MainActor () async -> Bool)?,
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) {
        self.data = data
        self.folder = folder
        self.clock = clock
        self.erase = erase
        self.announce = announce
    }

    /// Writes the export and presents the share sheet. A failure leaves no
    /// file and shows `exportFailedMessage`.
    func export() async {
        guard !isExporting, !isDeleting, exportFile == nil else { return }
        isExporting = true
        defer { isExporting = false }
        let now = clock()
        do {
            let json = try await data.exportJSON(exportedAt: now)
            exportFile = try folder.write(json, date: now)
        } catch {
            folder.remove()
            Self.log.error("export failed: \(String(describing: type(of: error)), privacy: .public)")
            errorMessage = Self.exportFailedMessage
        }
    }

    /// The share sheet closed or finished. Removes the export folder by its
    /// exact path. Safe to call more than once.
    func finishExport() {
        exportFile = nil
        folder.remove()
    }

    /// Runs the erase once. Success announces `deletedMessage`; the
    /// coordinator has already returned to onboarding by then. A failure
    /// shows `deleteFailedMessage`, and nothing was removed.
    func deleteEverything() async {
        guard let erase, !isDeleting, !isExporting else { return }
        isDeleting = true
        defer { isDeleting = false }
        if await erase() {
            announce(Self.deletedMessage)
        } else {
            errorMessage = Self.deleteFailedMessage
        }
    }
}
