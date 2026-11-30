import Foundation

extension FondestTabRoot {
    /// Contact Detail's channel sheet model, built when the user taps Change.
    /// A pick runs the pass for that one contact (§9 "channel change → run").
    /// Composed here, like `makeContactWindowEditor`, because
    /// `FondestApp.swift` is near SwiftLint's 500-line limit.
    @MainActor
    static func makeChannelChoiceViewModel(
        contact: Contact,
        runtime: AppRuntime,
        entitlement: EntitlementStore? = nil
    ) -> ChannelChoiceViewModel {
        ChannelChoiceViewModel(
            contact: contact,
            contacts: runtime.environment.contacts,
            profile: runtime.environment.profile,
            runPass: { try await runtime.scheduler.run(for: $0) },
            entitlement: entitlement
        )
    }

    /// The Edit Contact form model, built once when the user taps Edit. A
    /// save runs the pass for that one contact, so its reminder names the
    /// new name. The UI-test runtimes get the in-memory DEBUG writer, so no
    /// UI test writes the simulator's address book.
    @MainActor
    static func makeEditContactViewModel(
        contact: Contact,
        runtime: AppRuntime,
        entitlement: EntitlementStore? = nil
    ) -> EditContactViewModel {
        EditContactViewModel(
            contact: contact,
            writer: contactsWriter(for: contact),
            contacts: runtime.environment.contacts,
            profile: runtime.environment.profile,
            runPass: { try await runtime.scheduler.run(for: $0) },
            entitlement: entitlement
        )
    }

    private static func contactsWriter(for contact: Contact) -> any ContactsWriting {
        #if DEBUG
        if let debug = DebugContactsWriter.forCurrentProcess {
            return SeededDebugContactsWriter(writer: debug, contact: contact)
        }
        #endif
        return CNContactsWriter()
    }
}
