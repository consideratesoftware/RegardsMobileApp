import Foundation
import Observation
import SwiftUI
import UIKit

/// State behind the Settings Calendar row (TF-12, ARCHITECTURE.md §10 item 7).
/// It copies the Contacts access row. There is no stored on/off: the iOS
/// permission is the switch, as for the Notifications row. One state per
/// `CalendarAuthorizationStatus`:
/// - `.notDetermined`: a button that raises the system prompt, then runs the
///   coordinator's pass so Calendar birthdays show at once.
/// - `.denied` and `.writeOnly`: a button that opens iOS Settings. Write-only
///   can't read events, so it counts as off (§11 item 3).
/// - `.restricted`: status text only. iOS Settings can't lift a restriction.
/// - `.fullAccess`: status text only.
///
/// `status` stays nil until the first read, so the row never shows a state the
/// system hasn't confirmed.
@Observable @MainActor
public final class CalendarAccessViewModel {
    public private(set) var status: CalendarAuthorizationStatus?
    /// True after the system request threw, so the tap didn't look dead.
    /// Cleared when a later request succeeds or the status changes.
    public private(set) var requestFailed = false
    /// True while a system request waits. The ask row shows busy and takes no
    /// tap, so a request queued behind a long Calendar read doesn't look dead.
    public private(set) var isRequesting = false

    public static let requestFailedMessage = "Couldn't ask for Calendar access. Try again."
    // The ask's copy, shared with the onboarding Calendar step.
    public static let askTitle = "Add birthdays from Calendar"
    public static let askSubtitle =
        "Reads birthdays from the calendars on this device. Contacts birthdays come first."
    public static let askHint = "iOS will ask to let this app read your calendars."

    private let source: any CalendarSource
    /// Runs after a grant. The launch coordinator passes
    /// `handleSceneActivation()`, which refreshes occasions and runs the pass.
    private let onGrant: @MainActor () async -> Void
    private let announce: @MainActor (String) -> Void
    /// Numbers each status read, assigned before its `await`. A read that
    /// arrives after a newer one was applied is dropped.
    private var latestReadNumber = 0
    private var appliedReadNumber = 0
    private static let log = FondestLogger.feature("CalendarAccess")

    public init(
        source: any CalendarSource,
        onGrant: @escaping @MainActor () async -> Void,
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) {
        self.source = source
        self.onGrant = onGrant
        self.announce = announce
    }

    /// True when the row offers iOS Settings: denied, or write-only.
    public var isOff: Bool { status == .denied || status == .writeOnly }

    /// Reads the current status. Called when Settings appears.
    public func load() async {
        await refresh()
    }

    /// Re-reads the status. Called when the scene becomes active, so a change
    /// made in iOS Settings shows up on return. Announces a change the row
    /// shows; the first read and an unchanged state stay silent.
    public func refresh() async {
        latestReadNumber += 1
        let readNumber = latestReadNumber
        let current = await source.currentAuthorization()
        guard readNumber > appliedReadNumber else { return }
        appliedReadNumber = readNumber
        let previous = status
        status = current
        guard let previous, previous != current else { return }
        requestFailed = false
        let message = Self.announcement(for: current)
        if let message, message != Self.announcement(for: previous) {
            announce(message)
        }
    }

    /// What VoiceOver hears when the row changes to `status`. Denied and
    /// write-only show the same row, so they share one message.
    /// `nonisolated`: it reads no state.
    nonisolated static func announcement(for status: CalendarAuthorizationStatus) -> String? {
        switch status {
        case .fullAccess: return "Calendar birthdays on"
        case .denied, .writeOnly: return "Calendar birthdays off"
        case .restricted: return "Calendar access restricted"
        case .notDetermined: return nil
        }
    }

    /// Raises the system prompt, but only from a known `.notDetermined`: iOS
    /// never re-prompts after a decision. The outcome is read back from the
    /// system. Runs `onGrant` once, and only after full access.
    public func requestAccess() async {
        guard status == .notDetermined, !isRequesting else { return }
        isRequesting = true
        defer { isRequesting = false }
        var requestThrew = false
        do {
            _ = try await source.requestAccess()
            requestFailed = false
        } catch {
            Self.log.error("calendar authorization request failed: \(error, privacy: .private)")
            requestThrew = true
        }
        await refresh()
        if requestThrew, status == .notDetermined {
            requestFailed = true
            announce(Self.requestFailedMessage)
        }
        if status == .fullAccess {
            await onGrant()
        }
    }

    /// Opens this app's page in iOS Settings. Takes the `OpenURLAction` so a
    /// test can see the URL. Only when the row is off.
    public func openCalendarSettings(using openURL: OpenURLAction) {
        guard isOff else { return }
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}
