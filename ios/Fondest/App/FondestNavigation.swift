import Foundation
import Observation
import SwiftUI

enum RegardsTab: String, CaseIterable, Hashable, Sendable {
    case overdue
    case upcoming
    case contacts
    case settings
}

/// Owns top-level selection and one independent navigation path per tab.
/// System requests return the requested tab to its root without disturbing
/// any other tab's preserved stack.
@Observable @MainActor
final class RegardsNavigationState {
    var selected: RegardsTab
    var overduePath = NavigationPath()
    var upcomingPath = NavigationPath()
    var contactsPath = NavigationPath()
    /// Typed, unlike the other paths: Settings pushes only its own routes,
    /// and the starter picker checks the top route before it pops.
    var settingsPath: [RegardsSettingsRoute] = []
    var contactsSearchText = ""

    init(selected: RegardsTab = .overdue) {
        self.selected = selected
    }

    func openRoot(_ tab: RegardsTab) {
        switch tab {
        case .overdue:
            overduePath = NavigationPath()
        case .upcoming:
            upcomingPath = NavigationPath()
        case .contacts:
            contactsPath = NavigationPath()
            contactsSearchText = ""
        case .settings:
            settingsPath = []
        }
        selected = tab
    }

    /// Opens a system request: the tab root, then the contact's detail when
    /// the request names one. Only Overdue takes a contact today.
    func open(_ request: RegardsIntentRouter.Request) {
        openRoot(request.tab)
        if let contactId = request.contactId, request.tab == .overdue {
            overduePath.append(contactId)
        }
    }
}

/// One explicit handoff point for system experiences that need to open the
/// app on a top-level destination. App Intents submit a request; the tab root
/// consumes it. No feature owns a hidden global routing side effect.
@Observable @MainActor
final class RegardsIntentRouter {
    struct Request: Equatable, Sendable {
        let id: UUID
        let tab: RegardsTab
        let contactId: UUID?
    }

    static let shared = RegardsIntentRouter()

    private(set) var request: Request?
#if DEBUG
    /// Test-only observation of the most recent submission. The app never
    /// consults this value; `request` remains the sole routing source of truth.
    private(set) var lastSubmittedRequest: Request?
#endif

    init() {}

    func submit(_ tab: RegardsTab, contactId: UUID? = nil) {
        let newRequest = Request(id: UUID(), tab: tab, contactId: contactId)
        request = newRequest
#if DEBUG
        lastSubmittedRequest = newRequest
#endif
    }

    func consume(_ id: UUID) {
        guard request?.id == id else { return }
        request = nil
    }
}
