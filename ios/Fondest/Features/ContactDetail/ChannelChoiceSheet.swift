import SwiftUI

/// Contact Detail's "Change preferred channel" sheet (R58). Same shape as
/// `LogOtherChannelSheet`, for the reasons its doc comment gives: a sheet we
/// build, its own `NavigationStack`, and Cancel outside the `List` so it is
/// always on screen and reachable.
struct ChannelChoiceSheet: View {
    let viewModel: ChannelChoiceViewModel
    let onSelect: (ChannelChoiceViewModel.Option) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List(viewModel.options, id: \.self) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        HStack {
                            Text(viewModel.label(for: option))
                                .foregroundStyle(FondestDS.ink)
                            Spacer()
                            if option == viewModel.selected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(FondestDS.accentInk)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(viewModel.label(for: option))
                    .accessibilityHint(Self.hint(for: option))
                    .accessibilityAddTraits(option == viewModel.selected ? .isSelected : [])
                    .accessibilityIdentifier(Self.identifier(for: option))
                }
                Button("Cancel", role: .cancel, action: onCancel)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    // Same hit-region fix as `LogOtherChannelSheet`'s Cancel.
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("contact-detail.channel-choice-cancel")
            }
            .navigationTitle("Preferred channel")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await viewModel.load() }
    }

    nonisolated static func hint(for option: ChannelChoiceViewModel.Option) -> String {
        switch option {
        case .useDefault: return "Follows the default channel in Settings."
        case .channel(.inPerson): return "Reach them in person. No app opens."
        case .channel: return "Reach them this way, even if the default changes."
        }
    }

    nonisolated static func identifier(for option: ChannelChoiceViewModel.Option) -> String {
        switch option {
        case .useDefault: return "contact-detail.channel-choice.default"
        case .channel(let channel): return "contact-detail.channel-choice.\(channel.rawValue)"
        }
    }
}
