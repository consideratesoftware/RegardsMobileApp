import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Fondest

/// TF-12: the Settings Calendar row's state. These drive
/// `CalendarAccessViewModel` with `FakeCalendarSource`, so no test raises the
/// system prompt. The row's shape (button or text, label, id) is covered by
/// the `ScreensAccessibilityTests+CalendarAccess` UI tests.
@MainActor
struct CalendarAccessViewModelTests {
    @Test(
        "Only an undecided status raises the prompt",
        arguments: [
            CalendarAuthorizationStatus.notDetermined, .denied, .restricted, .writeOnly, .fullAccess,
        ]
    )
    func requestRaisesThePromptOnlyFromNotDetermined(status: CalendarAuthorizationStatus) async {
        let source = FakeCalendarSource(status: status)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()

        await viewModel.requestAccess()

        #expect(await source.requestCount == (status == .notDetermined ? 1 : 0))
    }

    @Test("A grant shows on and runs the pass once")
    func grantRunsThePassOnce() async {
        let source = FakeCalendarSource(status: .notDetermined, requestOutcome: .grant)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()

        await viewModel.requestAccess()
        // A second tap after the grant must not prompt or run another pass.
        await viewModel.requestAccess()

        #expect(viewModel.status == .fullAccess)
        #expect(probe.passCount == 1)
        #expect(await source.requestCount == 1)
        #expect(!viewModel.requestFailed)
    }

    @Test("A denial shows off and runs no pass")
    func denialRunsNoPass() async {
        let source = FakeCalendarSource(status: .notDetermined, requestOutcome: .deny)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()

        await viewModel.requestAccess()

        #expect(viewModel.status == .denied)
        #expect(viewModel.isOff)
        #expect(probe.passCount == 0)
        #expect(!viewModel.requestFailed)
        #expect(probe.messages == ["Calendar birthdays off"])
    }

    @Test("A request that throws shows the error line and runs no pass")
    func requestFailureShowsTheMessage() async {
        let source = FakeCalendarSource(status: .notDetermined, requestOutcome: .fail)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()

        await viewModel.requestAccess()

        #expect(viewModel.status == .notDetermined)
        #expect(viewModel.requestFailed)
        #expect(probe.messages == [CalendarAccessViewModel.requestFailedMessage])
        #expect(probe.passCount == 0)

        // A change made in iOS Settings clears the line.
        await source.setStatus(.fullAccess)
        await viewModel.refresh()
        #expect(!viewModel.requestFailed)
    }

    @Test("A status change is announced, and denied to write-only is not")
    func statusChangeIsAnnounced() async {
        let source = FakeCalendarSource(status: .denied)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()

        await source.setStatus(.fullAccess)
        await viewModel.refresh()
        await source.setStatus(.restricted)
        await viewModel.refresh()
        await source.setStatus(.denied)
        await viewModel.refresh()
        // Same row as denied: nothing new to hear.
        await source.setStatus(.writeOnly)
        await viewModel.refresh()

        #expect(probe.messages == [
            "Calendar birthdays on", "Calendar access restricted", "Calendar birthdays off",
        ])
    }

    @Test("The first read and an unchanged status stay silent")
    func firstReadIsSilent() async {
        let source = FakeCalendarSource(status: .fullAccess)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        #expect(viewModel.status == nil)

        await viewModel.load()
        await viewModel.refresh()

        #expect(viewModel.status == .fullAccess)
        #expect(probe.messages.isEmpty)
        #expect(probe.passCount == 0)
    }

    /// Write-only can't read events (§11 item 3), so the row is off: it opens
    /// iOS Settings and never prompts.
    @Test("Write-only shows as off and opens iOS Settings")
    func writeOnlyShowsAsOff() async {
        let source = FakeCalendarSource(status: .writeOnly)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()
        let opened = OpenedURLs()

        viewModel.openCalendarSettings(using: OpenURLAction { url in
            opened.urls.append(url)
            return .handled
        })
        await viewModel.requestAccess()

        #expect(viewModel.isOff)
        #expect(opened.urls.map(\.absoluteString) == [UIApplication.openSettingsURLString])
        #expect(await source.requestCount == 0)
        #expect(probe.passCount == 0)
    }

    /// A request waits behind a long Calendar read on the source's queue. Fails on old code, where the row had
    /// no busy state to read (`isRequesting` was private).
    @Test("A request shows busy until the source answers, and a second tap asks nothing")
    func requestShowsBusyUntilTheSourceAnswers() async throws {
        let source = FakeCalendarSource(status: .notDetermined, requestOutcome: .grant)
        let gate = AsyncGate()
        await source.holdNextRequest(on: gate)
        let probe = Probe()
        let viewModel = Self.viewModel(source, probe)
        await viewModel.load()
        #expect(!viewModel.isRequesting)

        let first = Task { await viewModel.requestAccess() }
        await gate.waitUntilArrived()

        #expect(viewModel.isRequesting)
        await viewModel.requestAccess()
        #expect(await source.requestCount == 1)
        #expect(viewModel.isRequesting)

        await gate.open()
        await first.value
        #expect(!viewModel.isRequesting)
        #expect(viewModel.status == .fullAccess)
        #expect(probe.passCount == 1)
    }

    private final class OpenedURLs {
        var urls: [URL] = []
    }

    /// Collects what the view model said and how often it ran the pass.
    @MainActor
    private final class Probe {
        var messages: [String] = []
        var passCount = 0
    }

    private static func viewModel(_ source: FakeCalendarSource, _ probe: Probe) -> CalendarAccessViewModel {
        CalendarAccessViewModel(
            source: source,
            onGrant: { probe.passCount += 1 },
            announce: { probe.messages.append($0) }
        )
    }
}
