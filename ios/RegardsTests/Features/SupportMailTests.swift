import Foundation
import Testing
@testable import Regards

/// TF-15: the Contact support email and the outside addresses. The row's
/// shape is covered by `ScreensAccessibilityTests+Links`.
struct SupportMailTests {
    private static let diagnostics = SupportMail.Diagnostics(
        appName: "Name",
        version: "1.0",
        build: "42",
        osVersion: "26.0",
        device: "iPhone17,1",
        access: "trial"
    )

    @Test("No address gives no URL, so the row hides")
    func noAddressGivesNoURL() {
        #expect(SupportMail.url(address: nil, diagnostics: Self.diagnostics) == nil)
        #expect(SupportMail.url(address: "", diagnostics: Self.diagnostics) == nil)
    }

    @Test("The URL carries the address, the subject and the diagnostics")
    func urlCarriesAddressSubjectAndDiagnostics() throws {
        let url = try #require(SupportMail.url(address: "help@example.com", diagnostics: Self.diagnostics))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(components.scheme == "mailto")
        #expect(components.path == "help@example.com")
        let items = components.queryItems ?? []
        #expect(items.map(\.name) == ["subject", "body"])
        #expect(items.first { $0.name == "subject" }?.value == "[Name 1.0 / iOS 26.0 / iPhone17,1]")
        #expect(
            items.first { $0.name == "body" }?.value
                == "\r\n\r\nVersion: 1.0\r\nBuild: 42\r\niOS: 26.0\r\nDevice: iPhone17,1\r\nAccess: trial"
        )
        // Every reserved character in the fields is percent-encoded, so none
        // of them can end a field early.
        let query = try #require(components.percentEncodedQuery)
        #expect(query.hasPrefix("subject=%5BName%201.0%20%2F%20iOS%2026.0%20%2F%20iPhone17%2C1%5D&body="))
        #expect(!query.contains(" "))
    }

    @Test("The body's labelled lines are exactly the 5 diagnostics")
    func bodyHoldsOnlyTheDiagnosticLines() throws {
        let url = try #require(SupportMail.url(address: "help@example.com", diagnostics: Self.diagnostics))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let body = try #require(components.queryItems?.first { $0.name == "body" }?.value)
        let lines = body.components(separatedBy: "\r\n")

        #expect(lines.prefix(2) == ["", ""], "The body starts with room for the user's message.")
        let labels = lines.dropFirst(2).map { $0.components(separatedBy: ": ").first ?? "" }
        #expect(labels == ["Version", "Build", "iOS", "Device", "Access"])
    }

    @Test("Outside links are HTTPS and the repository links share its root")
    func publicLinksAreHTTPSAndTheRepositoryLinksShareItsRoot() {
        let links = [PublicLinks.repository, PublicLinks.buildSteps, PublicLinks.networkCheck, PublicLinks.journal]
        for link in links {
            #expect(link.scheme == "https", "\(link) should be HTTPS.")
        }
        let root = PublicLinks.repository.absoluteString
        #expect(PublicLinks.buildSteps.absoluteString == root + "/blob/main/ios/README.md")
        #expect(PublicLinks.networkCheck.absoluteString == root + "/blob/main/scripts/check-no-network.sh")
        // Transparency's "Read the source" detail is the same address, so a
        // rename can't show one repository and open another.
        #expect(PublicLinks.repositoryLabel == String(root.dropFirst("https://".count)))
    }
}
