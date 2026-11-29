import SwiftUI

/// Settings' "Your data" card (TF-15, ARCHITECTURE.md §10 item 7). Export my
/// data hands a JSON file to the share sheet. Delete everything asks first,
/// then erases this app's data and returns to setup. Neither row is ever
/// locked: a user can always take their data and remove it (§14 PR32 row).
struct SettingsDataSection: View {
    let viewModel: DataControlsViewModel
    @State private var isConfirmingDelete = false

    var body: some View {
        SectionHeader("Your data")
        RegardsCard {
            VStack(spacing: 0) {
                Button {
                    Task { await viewModel.export() }
                } label: {
                    row(
                        title: viewModel.isExporting ? "Preparing…" : "Export my data",
                        subtitle: "A JSON file of everything this app stores.",
                        ink: RegardsDS.ink,
                        isBusy: viewModel.isExporting
                    )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isExporting || viewModel.isDeleting)
                .accessibilityIdentifier("settings.export-data")
                .accessibilityLabel("Export my data")
                .accessibilityValue(viewModel.isExporting ? "Preparing" : "")
                .accessibilityHint("Opens the share sheet with a JSON file. Save to Files is one choice.")
                if viewModel.canDelete {
                    Hair(inset: 16)
                    Button {
                        isConfirmingDelete = true
                    } label: {
                        row(
                            title: viewModel.isDeleting ? "Deleting…" : "Delete everything",
                            subtitle: "Removes all data in this app. Contacts and Calendar stay as they are.",
                            ink: RegardsDS.danger,
                            isBusy: viewModel.isDeleting
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isDeleting || viewModel.isExporting)
                    .accessibilityIdentifier("settings.delete-everything")
                    .accessibilityLabel("Delete everything")
                    .accessibilityValue(viewModel.isDeleting ? "Deleting" : "")
                    .accessibilityHint(
                        "Asks first, then removes all data in this app. Contacts and Calendar stay as they are."
                    )
                }
            }
        }
        .alert("Delete everything?", isPresented: $isConfirmingDelete) {
            Button("Delete everything", role: .destructive) {
                Task { await viewModel.deleteEverything() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This removes the people you track, your reminders, notes and history from this app, "
                    + "and returns it to setup. Your Contacts and Calendar are not changed. This can't be undone."
            )
        }
        .alert(
            viewModel.errorMessage ?? "",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        }
        .sheet(
            isPresented: Binding(
                get: { viewModel.exportFile != nil },
                set: { if !$0 { viewModel.finishExport() } }
            ),
            onDismiss: { viewModel.finishExport() },
            content: {
                if let url = viewModel.exportFile {
                    ActivityShareSheet(url: url) { viewModel.finishExport() }
                        .ignoresSafeArea()
                }
            }
        )
    }

    private func row(title: String, subtitle: String, ink: Color, isBusy: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ink)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(RegardsDS.muted)
            }
            Spacer()
            if isBusy {
                // The row's value says what it is doing, so the spinner is hidden.
                ProgressView()
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
