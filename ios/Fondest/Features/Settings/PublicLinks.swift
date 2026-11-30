import Foundation

/// Every address outside the app that the app opens. The rename sets these
/// values, so no other file names a repository, journal or support address.
///
/// The URL literals are fixed and valid, so each force unwrap can't fail;
/// `SupportMailTests` reads every one of them.
enum PublicLinks {
    /// The public source repository (confirmed public on 2026-11-29).
    static let repository = URL(string: "https://github.com/consideratesoftware/FondestMobileApp")!
    /// The steps to build the app from source.
    static let buildSteps = repository.appending(path: "blob/main/ios/README.md")
    /// The CI script that fails the build on any networking call site (§11).
    static let networkCheck = repository.appending(path: "blob/main/scripts/check-no-network.sh")
    /// "Behind the App", the build journal (ARCHITECTURE.md §11b).
    static let journal = URL(string: "https://sdahiya.substack.com")!
    /// The support mailbox. Nil hides the Contact support row until an address exists.
    static let supportAddress: String? = nil

    /// The repository as Transparency shows it: host and path, no scheme.
    static var repositoryLabel: String {
        (repository.host(percentEncoded: false) ?? "") + repository.path(percentEncoded: false)
    }
}
