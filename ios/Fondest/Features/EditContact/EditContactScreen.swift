import SwiftUI
import UIKit

/// The Edit Contact form (ARCHITECTURE.md §7 write-back, §10 item 5). It
/// edits the first name, last name, phones and emails on the system card and
/// shows the Fondest-local notes read-only. Save appears only while the form
/// holds a change. While it does, Cancel replaces Back and asks before
/// dropping the change. While a save runs, Close replaces Cancel: it leaves
/// without asking and the save finishes, so an escape route is always on
/// screen (R13).
public struct EditContactScreen: View {
    @Bindable var viewModel: EditContactViewModel
    /// Contact Detail's reload and announcement, run after a save.
    let onSaved: @MainActor () async -> Void

    @State private var showsDiscardAlert = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    public init(viewModel: EditContactViewModel, onSaved: @escaping @MainActor () async -> Void) {
        self.viewModel = viewModel
        self.onSaved = onSaved
    }

    public var body: some View {
        content
            .background(FondestDS.background.ignoresSafeArea())
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("screen.edit-contact")
            .navigationTitle("Edit Contact")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(viewModel.replacesBack)
            .toolbar {
                if viewModel.replacesBack {
                    ToolbarItem(placement: .topBarLeading) {
                        // Cancel's Discard could race the write, so a save in
                        // flight offers Close, which leaves and lets it finish.
                        if viewModel.isSaving {
                            Button("Close") {
                                viewModel.leaveDuringSave()
                                dismiss()
                            }
                            .accessibilityHint("Your changes keep saving.")
                            .accessibilityIdentifier("edit-contact.close")
                        } else {
                            Button("Cancel") { showsDiscardAlert = true }
                                .accessibilityIdentifier("edit-contact.cancel")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        // While locked, Save keeps its text and opens the
                        // paywall over the form, so nothing typed is lost.
                        let title = viewModel.isSaving ? "Saving…" : "Save"
                        Button(title) { save() }
                            .fontWeight(.semibold)
                            .disabled(viewModel.isSaving)
                            .accessibilityLabel(viewModel.isLocked ? EntitlementStore.lockedLabel(title) : title)
                            .accessibilityHint(viewModel.isLocked ? EntitlementStore.lockedHint : "")
                            .accessibilityIdentifier("edit-contact.save")
                    }
                }
            }
            .alert("Discard your changes?", isPresented: $showsDiscardAlert) {
                // A save that started after the alert opened can't be
                // stopped, so Discard leaves it to finish and dismiss.
                Button("Discard", role: .destructive) {
                    guard !viewModel.isSaving else { return }
                    dismiss()
                }
                Button("Keep editing", role: .cancel) {}
            }
            .task { await viewModel.load() }
            .onChange(of: scenePhase) { _, phase in
                // Back from Settings, where the user may have shared this contact.
                guard phase == .active else { return }
                Task { await viewModel.reloadIfBlocked() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .accessOff(let status):
            message(Self.accessOffMessage, action: EditContactViewModel.accessAction(for: status))
        case .contactNotFound:
            message(
                Self.notFoundMessage,
                action: viewModel.accessStatus == .limited ? .openSettings : nil
            )
        case .loadFailed:
            ScrollView {
                VStack(spacing: 16) {
                    messageText("Couldn't read this contact from Contacts.")
                    Button("Try again") { Task { await viewModel.load() } }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("edit-contact.try-again")
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
        case .form, .saving, .saveFailed:
            form
        }
    }

    // MARK: - Form

    private var form: some View {
        Form {
            if case .saveFailed(let error) = viewModel.state {
                Section { saveFailedBanner(error) }
            }
            Section {
                field("First name", text: $viewModel.givenName, identifier: "edit-contact.field-first")
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                field("Last name", text: $viewModel.familyName, identifier: "edit-contact.field-last")
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                if let nameMessage = viewModel.nameMessage {
                    Text(nameMessage)
                        .font(.footnote)
                        .foregroundStyle(FondestDS.danger)
                        .accessibilityIdentifier("edit-contact.name-message")
                }
            } header: {
                Text("Name")
            }
            Section {
                ForEach(viewModel.phones.indices, id: \.self) { index in
                    let label = Self.rowLabel(viewModel.phones[index].labelText, fallback: "phone")
                    field(
                        label,
                        spoken: "Phone, \(label)",
                        text: rowBinding(isPhone: true, index),
                        identifier: "edit-contact.field-phone-\(index)"
                    )
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                }
                Button("Add phone") { viewModel.addPhone() }
                    .accessibilityIdentifier("edit-contact.add-phone")
            } header: {
                Text("Phone")
            } footer: {
                Text("Clear a number to remove it.")
            }
            Section {
                ForEach(viewModel.emails.indices, id: \.self) { index in
                    let label = Self.rowLabel(viewModel.emails[index].labelText, fallback: "email")
                    field(
                        label,
                        spoken: "Email, \(label)",
                        text: rowBinding(isPhone: false, index),
                        identifier: "edit-contact.field-email-\(index)"
                    )
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                Button("Add email") { viewModel.addEmail() }
                    .accessibilityIdentifier("edit-contact.add-email")
            } header: {
                Text("Email")
            } footer: {
                Text("Clear an address to remove it.")
            }
            Section {
                Text(viewModel.notes.isEmpty ? "No notes." : viewModel.notes)
                    .foregroundStyle(viewModel.notes.isEmpty ? FondestDS.muted : FondestDS.ink)
                    .accessibilityIdentifier("edit-contact.notes")
            } header: {
                Text("Notes")
            } footer: {
                Text("Notes stay on this device. They are never saved to Contacts.")
            }
        }
        .disabled(viewModel.isSaving)
    }

    /// A text field with its label shown above it. VoiceOver reads `spoken`
    /// (or the label) from the field itself, so the caption is hidden from it.
    private func field(
        _ label: String,
        spoken: String? = nil,
        text: Binding<String>,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(FondestDS.muted)
                .accessibilityHidden(true)
            TextField(label, text: text)
                .foregroundStyle(FondestDS.ink)
                .accessibilityLabel(spoken ?? label)
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 2)
    }

    /// Bound through the row's index with a bounds check, the way the
    /// Reminder Windows range rows are: a save can shorten the rows while a
    /// field for a dropped row is still on screen.
    private func rowBinding(isPhone: Bool, _ index: Int) -> Binding<String> {
        Binding(
            get: { viewModel.rowValue(isPhone: isPhone, at: index) },
            set: { viewModel.setRowValue($0, isPhone: isPhone, at: index) }
        )
    }

    private func saveFailedBanner(_ error: ContactsWriteError) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Self.saveFailedMessage(error))
                .font(.footnote)
                .foregroundStyle(FondestDS.accentInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("edit-contact.save-failed")
            if case .accessOff(let status) = error, let action = EditContactViewModel.accessAction(for: status) {
                accessButton(action)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Messages

    /// In a `ScrollView`, which also keeps the screen's identifier off the
    /// message's own elements, and lets long text scroll at large sizes.
    private func message(_ text: String, action: EditContactViewModel.AccessAction?) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                messageText(text)
                if let action { accessButton(action) }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func messageText(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(FondestDS.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("edit-contact.message")
    }

    @ViewBuilder
    private func accessButton(_ action: EditContactViewModel.AccessAction) -> some View {
        switch action {
        case .openSettings:
            Button("Open Settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("edit-contact.open-settings")
        case .allowAccess:
            Button("Allow Contacts access") { Task { await viewModel.allowAccess() } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("edit-contact.allow-access")
        }
    }

    private func save() {
        guard viewModel.allowsChange() else { return }
        Task {
            guard await viewModel.save() else { return }
            // Close already left; a second dismiss could pop Contact Detail.
            if !viewModel.leftDuringSave { dismiss() }
            await onSaved()
        }
    }

    nonisolated static let accessOffMessage = "Contacts access is off, so changes can't be saved to Contacts."
    nonisolated static let notFoundMessage =
        "This contact can't be found in Contacts. It may have been deleted, or it isn't shared with this app."

    nonisolated static func saveFailedMessage(_ error: ContactsWriteError) -> String {
        switch error {
        case .accessOff: return "\(accessOffMessage) Your changes are still here."
        case .contactNotFound: return "This contact can't be found in Contacts. Your changes are still here."
        case .saveFailed: return "Couldn't save to Contacts. Your changes are still here. Try again."
        }
    }

    nonisolated static func rowLabel(_ labelText: String, fallback: String) -> String {
        labelText.isEmpty ? fallback : labelText
    }
}
