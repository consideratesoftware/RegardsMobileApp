import Foundation
import Testing
@testable import Regards

/// TF-08 slice 3 (R58): the coordinator hands the stored default channel to
/// the importer.
extension AppLaunchCoordinatorTests {
    @Test("First-launch import uses the stored default channel")
    func firstLaunchImportUsesTheStoredDefault() async throws {
        let environment = try ProductionRepositoryFactory.makeInMemoryEnvironment()
        var profile = try await environment.profile.fetch()
        profile.defaultChannel = .whatsapp
        try await environment.profile.save(profile)
        let source = ScriptedLaunchContactsSource(status: .authorized, contacts: [
            SystemContact(identifier: "dc-1", givenName: "Dee", familyName: "Fault",
                          phoneNumbers: ["+1 555 010 2003"], emailAddresses: []),
        ])
        let launch = coordinator(environment: environment, source: source)

        await launch.start()

        let imported = try #require(try await environment.contacts.fetchAll().first)
        #expect(imported.preferredChannel == .whatsapp)
        #expect(imported.preferredChannelValue == "+15550102003")
    }
}
