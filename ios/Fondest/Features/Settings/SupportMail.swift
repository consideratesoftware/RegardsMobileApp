import Darwin
import Foundation

/// The Contact support email (ARCHITECTURE.md §11a): a `mailto:` URL with a
/// subject and a body the user reads before sending. It holds the app
/// version, build, iOS version, device model and access tier, and no contact
/// data.
enum SupportMail {
    struct Diagnostics: Equatable, Sendable {
        var appName: String
        var version: String
        var build: String
        var osVersion: String
        var device: String
        var access: String

        /// This install's values. The app name comes from the bundle, so the
        /// rename changes the subject with no code edit.
        static func current(tier: EntitlementTier?) -> Diagnostics {
            let info = Bundle.main.infoDictionary ?? [:]
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let osVersion = os.patchVersion == 0
                ? "\(os.majorVersion).\(os.minorVersion)"
                : "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            return Diagnostics(
                appName: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "App",
                version: info["CFBundleShortVersionString"] as? String ?? "unknown",
                build: info["CFBundleVersion"] as? String ?? "unknown",
                osVersion: osVersion,
                device: machineIdentifier(),
                access: tier?.rawValue ?? "unknown"
            )
        }

        /// The model id, such as "iPhone17,1", from `uname`.
        private static func machineIdentifier() -> String {
            var system = utsname()
            uname(&system)
            let machine = withUnsafeBytes(of: &system.machine) { bytes in
                String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
            }
            return machine.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        }
    }

    /// Nil when there is no address, so the row hides.
    static func url(address: String?, diagnostics: Diagnostics) -> URL? {
        guard let address, !address.isEmpty else { return nil }
        let subject = "[\(diagnostics.appName) \(diagnostics.version) / iOS \(diagnostics.osVersion)"
            + " / \(diagnostics.device)]"
        // A blank line first, for the user's message. RFC 6068 asks for CRLF
        // line breaks in a mailto body.
        let body = (["", ""] + diagnosticLines(diagnostics)).joined(separator: "\r\n")
        return URL(string: "mailto:\(address)?subject=\(encode(subject))&body=\(encode(body))")
    }

    static func diagnosticLines(_ diagnostics: Diagnostics) -> [String] {
        [
            "Version: \(diagnostics.version)",
            "Build: \(diagnostics.build)",
            "iOS: \(diagnostics.osVersion)",
            "Device: \(diagnostics.device)",
            "Access: \(diagnostics.access)",
        ]
    }

    /// Percent-encodes everything except unreserved characters, so `&`, `=`,
    /// `+` and spaces can't end a field early.
    private static func encode(_ text: String) -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        // Nil only for text that isn't valid Unicode, which a Swift String
        // can't hold, so the empty fallback is never used.
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
