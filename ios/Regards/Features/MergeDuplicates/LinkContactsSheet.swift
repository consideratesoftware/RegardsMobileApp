import SwiftUI

/// Link two contacts (TF-10, §10 item 6): pick 2 cards the detector didn't
/// pair, then Link puts them at the top of Suggestions as a "picked by you"
/// card. The merge itself is that card's Merge button, so the primary picker
/// is the same. Writes nothing. Merge Duplicates checks the lock before it
/// opens this sheet.
struct LinkContactsSheet: View {
    let viewModel: MergeDuplicatesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [UUID] = []
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            let visible = viewModel.linkChoices(firstPick: picks.first, searchText: searchText)
            List {
                Section {
                    ForEach(visible) { contact in
                        row(contact)
                    }
                } header: {
                    Text("\(picks.count) of 2 picked")
                        .accessibilityIdentifier("link-contacts.count")
                }
            }
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .searchable(text: $searchText, prompt: "Search contacts")
            .navigationTitle("Link two contacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("link-contacts.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Link") {
                        guard picks.count == 2 else { return }
                        viewModel.addPickedPair(picks[0], picks[1])
                        dismiss()
                    }
                    .disabled(picks.count != 2)
                    .accessibilityHint("Adds the 2 cards to Suggestions, where Merge joins them.")
                    .accessibilityIdentifier("link-contacts.link")
                }
            }
            .accessibilityIdentifier("screen.link-contacts")
        }
    }

    private func row(_ contact: Contact) -> some View {
        let isPicked = picks.contains(contact.id)
        let member = MergeDuplicatesViewModel.member(from: contact)
        return Button {
            toggle(contact.id)
        } label: {
            HStack(spacing: 12) {
                Avatar(name: contact.displayName, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(contact.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(RegardsDS.ink)
                    if let handle = member.phone ?? member.email {
                        Text(handle)
                            .font(RegardsFont.mono(.caption))
                            .foregroundStyle(RegardsDS.muted)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isPicked ? RegardsDS.accentInk : RegardsDS.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // `.accessibilityRepresentation`, as on `OverdueRow` (R52): in a
        // `List`, a `Button`-rooted row leaked its name, handle and avatar
        // as 4 child elements with only `.accessibilityLabel`. A `Button`
        // representation keeps the button trait and leaves 0 children.
        .accessibilityRepresentation {
            Button {
                toggle(contact.id)
            } label: {
                Text(CandidateCard.memberLabel(member, isPrimary: false))
            }
        }
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("link-contacts.row")
    }

    /// A picked card unpicks. With 2 picked, a third pick replaces the second.
    private func toggle(_ id: UUID) {
        if let index = picks.firstIndex(of: id) {
            picks.remove(at: index)
        } else if picks.count < 2 {
            picks.append(id)
        } else {
            picks[1] = id
        }
    }
}
