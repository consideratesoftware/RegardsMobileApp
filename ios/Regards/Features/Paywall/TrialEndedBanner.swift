import SwiftUI

/// The soft lock's banner (ARCHITECTURE.md §14 PR32). It sits above every tab
/// while the tier is free and is one button that opens the paywall. It says
/// that reminders keep working, because they do: only the setup editors in
/// Settings are held back.
struct TrialEndedBanner: View {
    let onUnlock: () -> Void

    var body: some View {
        Button(action: onUnlock) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your free trial has ended.")
                        .font(.subheadline.weight(.semibold))
                    Text("Reminders keep working. Unlock to change your setup.")
                        .font(.footnote)
                }
                .foregroundStyle(RegardsDS.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RegardsDS.accentInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(RegardsDS.accentSoft)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your free trial has ended. Reminders keep working. Unlock to change your setup.")
        .accessibilityHint("Opens the unlock screen.")
        .accessibilityIdentifier("trial-ended.banner")
    }
}
