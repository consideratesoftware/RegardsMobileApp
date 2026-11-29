import SwiftUI

/// The Settings Calendar row (TF-12), under Contacts access in the People
/// card. Renders nothing until the first status read. Each state is written
/// out: they differ in button trait, icon, and VoiceOver label. Copy names no
/// app.
struct CalendarAccessRow: View {
    let viewModel: CalendarAccessViewModel
    var isFocused: AccessibilityFocusState<Bool>.Binding
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let status = viewModel.status {
            VStack(spacing: 0) {
                switch status {
                case .notDetermined:
                    Button {
                        Task { await viewModel.requestAccess() }
                    } label: {
                        text(
                            CalendarAccessViewModel.askTitle,
                            CalendarAccessViewModel.askSubtitle,
                            isBusy: viewModel.isRequesting
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isRequesting)
                    .accessibilityFocused(isFocused)
                    .accessibilityIdentifier("settings.calendar-access")
                    .accessibilityLabel(CalendarAccessViewModel.askTitle)
                    .accessibilityValue(viewModel.isRequesting ? "Waiting" : "")
                    .accessibilityHint(CalendarAccessViewModel.askHint)
                case .denied, .writeOnly:
                    Button {
                        viewModel.openCalendarSettings(using: openURL)
                    } label: {
                        text(
                            "Open iOS Settings",
                            "Calendar access is off. Birthdays come from Contacts only.",
                            showsArrow: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityFocused(isFocused)
                    .accessibilityIdentifier("settings.calendar-access")
                    // The state is in the label, so it is heard with hints off.
                    .accessibilityLabel("Calendar birthdays off. Open iOS Settings")
                    .accessibilityHint("Opens this app's settings in iOS.")
                case .restricted:
                    // No button: iOS Settings can't lift a restriction.
                    text(
                        "Calendar access restricted",
                        "Calendar access is restricted on this device. Birthdays come from Contacts only."
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused(isFocused)
                    .accessibilityIdentifier("settings.calendar-access")
                case .fullAccess:
                    // Plain text: nothing is left to do, so a control would be inert.
                    text(
                        "Calendar birthdays on",
                        "Birthdays in your calendars become reminders. Contacts birthdays come first."
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused(isFocused)
                    .accessibilityIdentifier("settings.calendar-access")
                }
                if viewModel.requestFailed {
                    Text(CalendarAccessViewModel.requestFailedMessage)
                        .font(.footnote)
                        .foregroundStyle(RegardsDS.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .accessibilityIdentifier("settings.calendar-access.error")
                }
                Hair(inset: 16)
            }
        }
    }

    private func text(
        _ title: String, _ subtitle: String, showsArrow: Bool = false, isBusy: Bool = false
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(RegardsDS.ink)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(RegardsDS.muted)
            }
            Spacer()
            if isBusy {
                // The row's value says "Waiting", so the spinner is hidden.
                ProgressView()
                    .accessibilityHidden(true)
            }
            if showsArrow {
                Image(systemName: "arrow.up.forward.app")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RegardsDS.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
