import AppIntents

/// App Shortcuts are an iOS 26 showcase surface. Earlier supported systems
/// retain the complete in-app experience without registering this integration.
@available(iOS 26.0, *)
extension FondestTab: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Fondest section"

    static let caseDisplayRepresentations: [FondestTab: DisplayRepresentation] = [
        .overdue: "Overdue",
        .upcoming: "Upcoming",
        .contacts: "Contacts",
        .settings: "Settings",
    ]
}

@available(iOS 26.0, *)
struct OpenFondestSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Fondest section"
    static let description = IntentDescription(
        "Open Fondest directly to Overdue, Upcoming, Contacts, or Settings."
    )
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Section")
    var section: FondestTab

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$section)")
    }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            FondestIntentRouter.shared.submit(section)
        }
        return .result()
    }
}

@available(iOS 26.0, *)
struct FondestAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenFondestSectionIntent(),
            phrases: [
                "Open \(\.$section) in \(.applicationName)",
                "Show \(\.$section) in \(.applicationName)",
            ],
            shortTitle: "Open Fondest",
            systemImageName: "heart.text.square"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .orange
}
