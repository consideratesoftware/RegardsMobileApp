import SwiftUI

/// The soft lock's banner (ARCHITECTURE.md §14 PR32). It sits above every tab
/// while the tier is free and is one button that opens the paywall. It says
/// that reminders keep working, because they do: the lock makes the app
/// read-only and never stops a reminder.
struct TrialEndedBanner: View {
    let onUnlock: () -> Void

    var body: some View {
        Button(action: onUnlock) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your free trial has ended.")
                        .font(.subheadline.weight(.semibold))
                    Text("Reminders keep working. Unlock to make changes.")
                        .font(.footnote)
                }
                .foregroundStyle(FondestDS.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(FondestDS.accentInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(FondestDS.accentSoft)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your free trial has ended. Reminders keep working. Unlock to make changes.")
        .accessibilityHint("Opens the unlock screen.")
        .accessibilityIdentifier("trial-ended.banner")
    }
}
