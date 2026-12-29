import Foundation

/// Ways to reach the author. Each address is in Info.plist, and one that is missing shows nothing.
enum Contact {
    static var email: URL? { mail(to: value("EnmaFeedback"), about: about) }
    static var issue: URL? { issue(at: value("EnmaIssues"), about: about) }
    static var donate: URL? { web(value("EnmaDonate")) }
    static var website: URL? { web(value("EnmaWebsite")) }

    /// All that is filled in for the user. Nothing from the clipboard or the history may ever be added.
    private static var about: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "Enma \(value("CFBundleShortVersionString") ?? "dev"), macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    private static func value(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

    static func web(_ address: String?) -> URL? { address.flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil } }

    static func mail(to address: String?, about: String) -> URL? {
        guard let address, address.contains("@") else { return nil }
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = address
        c.queryItems = [URLQueryItem(name: "subject", value: "Enma feedback"), URLQueryItem(name: "body", value: "\n\n\(about)")]
        return c.url
    }

    static func issue(at address: String?, about: String) -> URL? {
        guard let url = web(address), var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = [URLQueryItem(name: "body", value: "\n\n\(about)")]
        return c.url
    }
}
