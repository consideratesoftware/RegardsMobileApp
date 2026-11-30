import SwiftUI

extension FondestTabRoot {
    /// The Settings tab's root screen. Split from `FondestApp.swift` at the
    /// lint length limit, so the view models it reads are internal rather
    /// than private.
    var settingsScreen: some View {
        SettingsScreen(
            notifications: notificationPermissionVM,
            contactsAccess: contactsAccessVM,
            calendarAccess: calendarAccessVM,
            defaultChannel: defaultChannelVM,
            entitlement: entitlement,
            dataControls: dataControlsVM
        )
    }
}
