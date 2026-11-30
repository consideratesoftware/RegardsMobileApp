import SwiftUI

/// Contact Detail's "Edit which card?" choice for a merged group (TF-10).
/// The editor writes one card, so Edit asks which. A `.sheet` with Cancel
/// outside the `List`, for the reasons in `LogOtherChannelSheet`'s doc
/// comment: a system `confirmationDialog` showed as a popover with no Cancel
/// that VoiceOver users could reach.
struct EditCardChoiceSheet: View {
    let choices: [ContactDetailViewModel.EditChoice]
    let onSelect: (UUID) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List(choices) { choice in
                    Button(choice.label) {
                        onSelect(choice.id)
                    }
                    .accessibilityHint("Edits this card only.")
                }
                Button("Cancel", role: .cancel, action: onCancel)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("contact-detail.edit-card-cancel")
            }
            .navigationTitle("Edit which card?")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
