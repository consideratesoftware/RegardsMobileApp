import SwiftUI

/// Settings' "About" card (ARCHITECTURE.md §10 item 7, §11a, §11b), shown in
/// every tier. "Behind the App" opens the journal in Safari. "Contact
/// support" shows only once `PublicLinks.supportAddress` is set, so the row
/// can't render without somewhere to write to.
struct SettingsAboutSection: View {
    /// Read at tap time for the Access line of the support email. Nil when
    /// the launch has no billing.
    let entitlement: EntitlementStore?
    @Environment(\.openURL) private var openURL
    /// The address to show when iOS refuses to open the email (no mail app).
    @State private var refusedAddress: String?

    var body: some View {
        SectionHeader("About")
        RegardsCard {
            VStack(spacing: 0) {
                linkRow(
                    id: "settings.behind-the-app",
                    title: "Behind the App",
                    subtitle: "The journal about how this app is made.",
                    hint: "Opens in Safari."
                ) {
                    openURL(PublicLinks.journal)
                }
                if let address = PublicLinks.supportAddress {
                    Hair(inset: 16)
                    linkRow(
                        id: "settings.contact-support",
                        title: "Contact support",
                        subtitle: "Writes an email with your app version and device.",
                        hint: "Opens a new email."
                    ) {
                        contactSupport(address: address)
                    }
                }
            }
        }
        .alert(
            "Couldn't open Mail",
            isPresented: Binding(
                get: { refusedAddress != nil },
                set: { if !$0 { refusedAddress = nil } }
            ),
            presenting: refusedAddress
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { address in
            Text("Write to \(address).")
        }
    }

    private func contactSupport(address: String) {
        let diagnostics = SupportMail.Diagnostics.current(tier: entitlement?.tier)
        guard let url = SupportMail.url(address: address, diagnostics: diagnostics) else {
            refusedAddress = address
            return
        }
        openURL(url) { accepted in
            if !accepted { refusedAddress = address }
        }
    }

    private func linkRow(
        id: String,
        title: String,
        subtitle: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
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
                Image(systemName: "arrow.up.forward.app")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RegardsDS.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }
}
