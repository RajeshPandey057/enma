import Foundation

/// Counts which features are used and sends the totals once a day, unless the user turns it off. In Europe it waits for a yes.
/// Nothing is counted before the user has seen the notice that says so.
/// The features are a fixed list, so nothing that was copied, typed or opened can end up in it.
@MainActor final class Usage: ObservableObject {
    enum Feature: String, CaseIterable { case paste, tools, details, ai, snippets, search, preview, fit, queue, pad, note, command, example, trail }

    /// Counts nothing until the app sets up a real one, so tests and demos never send.
    static var shared = Usage(key: nil)

    private let key: String?
    private let defaults: UserDefaults
    private let post: (URLRequest) async -> Bool
    private var sending = false
    /// Without a project key there is nowhere to send to, so Settings shows nothing about it.
    var isAvailable: Bool { key != nil }
    @Published private(set) var isOn: Bool
    /// The notice at launch has been closed, or the switch was used.
    @Published private(set) var isKnown: Bool
    var needsNotice: Bool { isAvailable && !isKnown }
    private var counting: Bool { key != nil && isKnown && isOn }

    /// Where a notice is not enough: the EU, Iceland, Liechtenstein, Norway, the United Kingdom and Switzerland.
    static let regionsToAsk: Set<String> = ["AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE", "IT", "LV", "LT", "LU", "MT", "NL",
                                            "PL", "PT", "RO", "SK", "SI", "ES", "SE", "IS", "LI", "NO", "GB", "CH"]
    let asksFirst: Bool

    static var builtInKey: String? { (Bundle.main.object(forInfoDictionaryKey: "EnmaUsageKey") as? String).flatMap { $0.hasPrefix("phc_") ? $0 : nil } }

    init(key: String?, defaults: UserDefaults = .standard, region: String? = Locale.current.region?.identifier, post: @escaping (URLRequest) async -> Bool = Usage.send) {
        self.key = key; self.defaults = defaults; self.post = post
        let answer = defaults.object(forKey: "usage") as? Bool
        // A Mac that names no region is asked too.
        asksFirst = region.map(Self.regionsToAsk.contains) ?? true
        isOn = answer ?? !asksFirst; isKnown = answer != nil
    }

    func answer(_ yes: Bool) {
        isOn = yes; isKnown = true
        // Turning it off also forgets the number and the counts, so turning it on later starts as someone new.
        for k in ["usage-id", "usage-counts", "usage-day"] { defaults.removeObject(forKey: k) }
        defaults.set(yes, forKey: "usage")
    }

    private var counts: [String: Int] { defaults.dictionary(forKey: "usage-counts") as? [String: Int] ?? [:] }
    private static func day(_ d: Date) -> String { d.formatted(.iso8601.year().month().day()) }

    func count(_ f: Feature, now: Date = Date()) {
        guard counting else { return }
        var c = counts
        c[f.rawValue, default: 0] += 1
        defaults.set(c, forKey: "usage-counts")
        if defaults.string(forKey: "usage-day") == nil { defaults.set(Self.day(now), forKey: "usage-day") }
    }

    /// Exactly what is sent. Settings shows this same text.
    var message: [String: Any] {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var p: [String: Any] = ["app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev", "macos": "\(v.majorVersion).\(v.minorVersion)",
                                // No profile of a person, and no place worked out from the network address.
                                "$process_person_profile": false, "$geoip_disable": true]
        for (k, n) in counts { p["used_\(k)"] = n }
        return ["event": "day", "distinct_id": defaults.string(forKey: "usage-id") ?? "a random number", "properties": p]
    }
    var preview: String {
        (try? JSONSerialization.data(withJSONObject: message, options: [.prettyPrinted, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Called now and then. Sends a finished day, and keeps it for later when there is no network.
    func sendIfDue(now: Date = Date()) async {
        guard let key, counting, !sending, let day = defaults.string(forKey: "usage-day"), day != Self.day(now), !counts.isEmpty else { return }
        sending = true
        defer { sending = false }
        if defaults.string(forKey: "usage-id") == nil { defaults.set(UUID().uuidString.lowercased(), forKey: "usage-id") }
        var body = message
        body["api_key"] = key
        body["timestamp"] = day + "T12:00:00Z"
        let sent = counts
        var r = URLRequest(url: URL(string: "https://eu.i.posthog.com/i/v0/e/")!, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The standard one names the Mac's system build.
        r.setValue("Enma", forHTTPHeaderField: "User-Agent")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // The user may have turned it off, or used something more, while it was on its way.
        guard await post(r), counting else { return }
        let rest = counts.merging(sent) { $0 - $1 }.filter { $0.value > 0 }
        defaults.set(rest, forKey: "usage-counts")
        if rest.isEmpty { defaults.removeObject(forKey: "usage-day") } else { defaults.set(Self.day(now), forKey: "usage-day") }
    }

    nonisolated static func send(_ r: URLRequest) async -> Bool {
        let quiet = URLSession(configuration: .ephemeral)
        defer { quiet.finishTasksAndInvalidate() }
        guard let (_, response) = try? await quiet.data(for: r), let code = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(code)
    }
}
