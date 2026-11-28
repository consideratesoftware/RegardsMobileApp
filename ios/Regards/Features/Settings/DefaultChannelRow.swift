import SwiftUI

/// The "Default channel" menu in Settings' Channels card (R58). Hidden until
/// the stored default is read, so it never shows a guess.
struct DefaultChannelRow: View {
    let viewModel: DefaultChannelViewModel

    var body: some View {
        if let selection = viewModel.selection {
            VStack(alignment: .leading, spacing: 0) {
                Picker("Default channel", selection: binding(selection)) {
                    ForEach(Channel.defaultChoices, id: \.self) { channel in
                        Text(channel.displayName).tag(channel)
                    }
                }
                .pickerStyle(.menu)
                .tint(RegardsDS.ink)
                .disabled(viewModel.isSaving)
                .accessibilityIdentifier("settings.default-channel")
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                if let message = viewModel.errorMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(RegardsDS.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .accessibilityIdentifier("settings.default-channel.error")
                }
            }
        }
    }

    private func binding(_ selection: Channel) -> Binding<Channel> {
        Binding(
            get: { viewModel.selection ?? selection },
            set: { newValue in Task { await viewModel.choose(newValue) } }
        )
    }
}
