import Foundation

/// Counts which features are used and sends the totals once a day, but only after the user said yes.
/// The features are a fixed list, so nothing that was copied, typed or opened can end up in it.
/// Counts are rounded and the random number changes every month, so nobody can be followed for long or told apart by an odd number.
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
    /// The question at launch was answered, or the switch was used.
    @Published private(set) var isKnown: Bool
    var needsAnswer: Bool { isAvailable && !isKnown }
    private var counting: Bool { key != nil && isOn }

    static var builtInKey: String? { (Bundle.main.object(forInfoDictionaryKey: "EnmaUsageKey") as? String).flatMap { $0.hasPrefix("phc_") ? $0 : nil } }

    init(key: String?, defaults: UserDefaults = .standard, post: @escaping (URLRequest) async -> Bool = Usage.send) {
        self.key = key; self.defaults = defaults; self.post = post
        let answer = defaults.object(forKey: "usage") as? Bool
        isOn = answer ?? false; isKnown = answer != nil
    }

    func answer(_ yes: Bool) {
        isOn = yes; isKnown = true
        // Turning it off also forgets the number and the counts, so turning it on later starts as someone new.
        for k in ["usage-id", "usage-month", "usage-counts", "usage-day"] { defaults.removeObject(forKey: k) }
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

    /// Down to 1, 2, 5, 10, 20, 50 and so on.
    static func rounded(_ n: Int) -> Int {
        var step = 1
        while step * 10 <= n { step *= 10 }
        return n >= step * 5 ? step * 5 : n >= step * 2 ? step * 2 : min(n, step)
    }

    /// Exactly what is sent. Settings shows this same text.
    var message: [String: Any] {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var p: [String: Any] = ["product": "enma-mac", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev", "macos": "\(v.majorVersion).\(v.minorVersion)",
                                // No profile of a person, and no place worked out from the network address.
                                "$process_person_profile": false, "$geoip_disable": true]
        for (k, n) in counts { p["used_\(k)"] = Self.rounded(n) }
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
        let month = String(day.prefix(7))
        if defaults.string(forKey: "usage-id") == nil || defaults.string(forKey: "usage-month") != month {
            defaults.set(UUID().uuidString.lowercased(), forKey: "usage-id"); defaults.set(month, forKey: "usage-month")
        }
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
