import Foundation

/// What Chromium browsers and VS Code say about a copy, beside the copy itself.
public enum Origin {
    public static let pageType = "org.chromium.source-url"
    public static let customType = "org.chromium.web-custom-data"

    /// Only ordinary web pages. Editors built on Chromium report internal addresses.
    public static func page(_ data: Data?) -> String? {
        guard let data, let s = String(data: data, encoding: .utf8)?.trimmed, var c = URLComponents(string: s),
              ["http", "https"].contains(c.scheme?.lowercased()), c.host?.isEmpty == false else { return nil }
        c.user = nil; c.password = nil
        return c.string.map(Transforms.cleanLink)
    }

    /// The editor's language name, such as "typescript".
    public static func language(_ data: Data?) -> String? {
        guard let json = data.flatMap(custom)?["vscode-editor-data"], let v = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let mode = v["mode"] as? String, mode.range(of: #"^[A-Za-z0-9+#._-]{1,30}$"#, options: .regularExpression) != nil else { return nil }
        return mode
    }

    /// Chromium packs web clipboard formats as: size, count, then name and value pairs of UTF-16 text padded to 4 bytes.
    static func custom(_ data: Data) -> [String: String]? {
        let b = [UInt8](data)
        var i = 4
        func int() -> Int? {
            guard i + 4 <= b.count else { return nil }
            defer { i += 4 }
            return Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
        }
        func string() -> String? {
            guard let n = int(), n <= (b.count - i) / 2 else { return nil }
            defer { i += (n * 2 + 3) / 4 * 4 }
            return String(decoding: (0..<n).map { UInt16(b[i + $0 * 2]) | UInt16(b[i + $0 * 2 + 1]) << 8 }, as: UTF16.self)
        }
        guard let count = int(), count <= 64 else { return nil }
        var out: [String: String] = [:]
        for _ in 0..<count { guard let k = string(), let v = string() else { return nil }; out[k] = v }
        return out
    }
}

/// "src/server.ts:42:7", as compilers, tests and stack traces print it.
public struct CodeRef: Equatable, Sendable {
    public let path: String, line: Int, column: Int?

    public static func all(in text: String) -> [CodeRef] {
        guard let re = try? NSRegularExpression(pattern: #"(?<![\w/:])((?:~/|\.{0,2}/)?(?:[\w@.+-]+/)*[\w@+-][\w@.+-]*\.[A-Za-z]\w{0,9})(?::|\((?=\d+[,)]))(\d{1,6})(?:[:,](\d{1,5}))?"#) else { return [] }
        let s = String(text.prefix(20_000)) as NSString
        var out: [CodeRef] = []
        for m in re.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            let r = CodeRef(path: s.substring(with: m.range(at: 1)), line: Int(s.substring(with: m.range(at: 2))) ?? 1,
                            column: m.range(at: 3).location == NSNotFound ? nil : Int(s.substring(with: m.range(at: 3))))
            if !out.contains(r) { out.append(r) }
        }
        return out
    }

    /// The file on disk, looked for from the given folders. Nil if there is none.
    public func resolved(in folders: [String]) -> String? {
        let p = (path as NSString).expandingTildeInPath
        return (p.hasPrefix("/") ? [p] : folders.map { ($0 as NSString).appendingPathComponent(p) })
            .map { ($0 as NSString).standardizingPath }.first { FileManager.default.fileExists(atPath: $0) }
    }
}

/// Short forms and commands for links to GitHub, and links for the short forms.
public enum GitHubLink {
    /// First parts of paths, media types and phrases that look just like "owner/repository".
    private static let notOwners: Set<String> = ["and", "or", "he", "she", "his", "her", "yes", "true", "on", "input", "read", "client", "text", "image", "audio", "video", "font", "application", "multipart", "model", "src", "lib", "libs", "bin", "usr", "etc", "var", "tmp", "opt", "dev", "home", "users", "docs", "doc", "test", "tests", "app", "apps", "packages", "scripts", "assets", "public", "dist", "build", "config", "node_modules", "components", "pages", "sources", "origin", "refs", "feature", "fix", "chore", "release", "hotfix", "settings", "orgs", "topics", "features", "sponsors", "marketplace", "search"]

    /// The page for "owner/repo", with "#12", "@commit" or "@v4" after it, or for a "git@github.com:" address.
    /// Whether it exists is not checked, because that would tell GitHub what was copied.
    public static func url(for s: String) -> URL? {
        let text = s.trimmed as NSString
        guard text.length < 200, let re = try? NSRegularExpression(pattern: #"^((?:ssh://)?git@github\.com[:/])?([A-Za-z0-9](?:-?[A-Za-z0-9]){0,38})/([A-Za-z0-9._-]{1,100}?)(?:\.git)?(?:#(\d{1,9})|@([A-Za-z0-9][A-Za-z0-9._-]*))?$"#),
              let m = re.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return nil }
        func part(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : text.substring(with: m.range(at: i)) }
        guard let owner = part(2), let repo = part(3), !repo.allSatisfy({ $0 == "." }) else { return nil }
        // "24/7" is no repository. An owner made of digits is rare enough to leave out.
        if part(1) == nil, notOwners.contains(owner.lowercased()) || owner.allSatisfy(\.isNumber) { return nil }
        var path = "\(owner)/\(repo)"
        // GitHub sends the number of a pull request on from here.
        if let n = part(4) { path += "/issues/\(n)" }
        if let r = part(5) { path += r.range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil ? "/commit/\(r)" : "/tree/\(r)" }
        return URL(string: "https://github.com/" + path)
    }

    public static func fields(_ s: String) -> [Field] {
        guard let c = URLComponents(string: s.trimmed), ["github.com", "www.github.com"].contains(c.host?.lowercased()) else { return [] }
        let p = c.path.split(separator: "/").map(String.init), safe = #"^[A-Za-z0-9._-]+$"#
        guard p.count >= 2, p.prefix(2).allSatisfy({ $0.range(of: safe, options: .regularExpression) != nil && !$0.hasPrefix("-") }),
              !["settings", "orgs", "topics", "features", "sponsors", "marketplace", "search"].contains(p[0]) else { return [] }
        let repo = p[1].hasSuffix(".git") ? String(p[1].dropLast(4)) : p[1], full = "\(p[0])/\(repo)"
        if p.count >= 4, ["pull", "issues"].contains(p[2]), let n = Int(p[3]) {
            return [Field("Short reference", "\(full)#\(n)")] + (p[2] == "pull" ? [Field("Check out command", "gh pr checkout \(n) -R \(full)")] : [])
        }
        if p.count >= 4, p[2] == "commit", p[3].range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil { return [Field("Short reference", "\(full)@\(p[3].prefix(7))")] }
        return p.count == 2 ? [Field("Clone command", "git clone https://github.com/\(full).git")] : []
    }
}

/// "option+n" and similar.
public struct KeyCombo: Equatable, Sendable {
    public let code: Int64, option: Bool, command: Bool, control: Bool, shift: Bool
    private static let codes: [String: Int64] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
                                                 "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
                                                 "-": 27, "=": 24, "/": 44, ".": 47, ",": 43, ";": 41, "'": 39, "\\": 42, "`": 50, "space": 49, "return": 36]
    public init?(_ s: String) {
        var parts = s.lowercased().split(separator: "+").map { String($0).trimmed }
        guard let key = parts.popLast(), let code = Self.codes[key] else { return nil }
        let mods = Set(parts.map { ["alt": "option", "opt": "option", "cmd": "command", "super": "command", "ctrl": "control"][$0] ?? $0 })
        // Without one of these, ordinary typing would set it off.
        guard mods.isSubset(of: ["option", "command", "control", "shift"]), !mods.isDisjoint(with: ["option", "command", "control"]) else { return nil }
        self.code = code; option = mods.contains("option"); command = mods.contains("command"); control = mods.contains("control"); shift = mods.contains("shift")
        name = key
    }
    /// For opening the list. Keys that already do something inside the list cannot open it as well.
    public init?(opening s: String) {
        guard let k = KeyCombo(s), !["a", "d", "e", "f", "h", "j", "k", "l", "m", "n", "o", "p", "r", "s", "t", "u", "w", "x", "z", ".", "/", "\\", "space", "return"].contains(k.name) else { return nil }
        self = k
    }
    public let name: String
    public var modifiers: String { (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") }
    public var label: String { modifiers + (name == "space" ? "Space" : name == "return" ? "↩" : name.uppercased()) }
}
