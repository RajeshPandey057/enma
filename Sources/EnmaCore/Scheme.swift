import Foundation

/// A terminal colour scheme. Reads Ghostty theme files and Windows Terminal JSON.
public struct Scheme: Hashable, Sendable {
    public var name: String
    public var background: Int, foreground: Int
    /// The 16 terminal colours, normal then bright.
    public var ansi: [Int]

    public init(name: String, background: Int, foreground: Int, ansi: [Int]) {
        self.name = name; self.background = background; self.foreground = foreground; self.ansi = ansi
    }

    public init?(ghostty text: String, name: String) {
        var palette: [Int: Int] = [:], bg: Int?, fg: Int?
        for e in ConfigFile(text).entries {
            switch e.key {
            case "background": bg = Self.hex(e.value)
            case "foreground": fg = Self.hex(e.value)
            case "palette":
                let p = e.value.split(separator: "=", maxSplits: 1).map { String($0).trimmed }
                if p.count == 2, let i = Int(p[0]), let c = Self.hex(p[1]) { palette[i] = c }
            default: break
            }
        }
        let all = (0..<16).compactMap { palette[$0] }
        guard let bg, let fg, all.count == 16 else { return nil }
        self.init(name: name, background: bg, foreground: fg, ansi: all)
    }

    public init?(windowsTerminal json: String, name: String? = nil) {
        // Published themes often carry trailing commas or comments, so values are picked out rather than decoded.
        guard let re = try? NSRegularExpression(pattern: #""(\w+)"\s*:\s*"([^"\n]*)""#) else { return nil }
        let s = json as NSString
        var v: [String: String] = [:]
        for m in re.matches(in: json, range: NSRange(location: 0, length: s.length)) { v[s.substring(with: m.range(at: 1))] = s.substring(with: m.range(at: 2)) }
        func c(_ k: String) -> Int? { v[k].flatMap(Self.hex) }
        let dark = ["black", "red", "green", "yellow", "blue", "purple", "cyan", "white"]
        let all = dark.compactMap(c) + dark.compactMap { c("bright" + $0.capitalized) }
        guard let bg = c("background"), let fg = c("foreground"), all.count == 16, let n = name ?? v["name"], !n.isEmpty else { return nil }
        self.init(name: n, background: bg, foreground: fg, ansi: all)
    }

    public var ghostty: String {
        (ansi.enumerated().map { "palette = \($0)=\(Self.string($1))" } + ["background = \(Self.string(background))", "foreground = \(Self.string(foreground))"]).joined(separator: "\n") + "\n"
    }

    /// The published list at terminalsplash.com. Entries that are not a complete scheme are left out.
    public static func terminalSplash(_ data: Data) -> [Scheme] {
        struct Entry: Decodable { let name: String, code: String }
        return ((try? JSONDecoder().decode([Entry].self, from: data)) ?? []).compactMap { e in
            let code = e.code.replacingOccurrences(of: #"<[^>]+>"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "\u{a0}", with: " ")
            return Scheme(windowsTerminal: code, name: fileName(e.name))
        }
    }

    /// Theme names become file names, and the names come from other people.
    public static func fileName(_ s: String) -> String {
        let kept = String(s.map { $0 == "/" || $0 == ":" || $0 == "," || $0.isNewline || $0.unicodeScalars.contains { $0.value < 32 } ? " " : $0 }).trimmed
        return String(kept.drop { $0 == "." }.prefix(80))
    }

    public static func hex(_ s: String) -> Int? {
        var h = s.trimmed.hasPrefix("#") ? String(s.trimmed.dropFirst()) : s.trimmed
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        if h.count == 8 { h = String(h.prefix(6)) }
        return h.count == 6 && h.allSatisfy(\.isHexDigit) ? Int(h, radix: 16) : nil
    }
    static func string(_ v: Int) -> String { String(format: "#%06x", v) }

    // MARK: Contrast

    public var isDark: Bool { Self.luminance(background) < Self.luminance(foreground) }

    public static func luminance(_ v: Int) -> Double {
        func f(_ s: Int) -> Double { let c = Double(v >> s & 255) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(16) + 0.7152 * f(8) + 0.0722 * f(0)
    }
    public static func contrast(_ a: Int, _ b: Int) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    public static func mix(_ a: Int, _ b: Int, _ t: Double) -> Int {
        [16, 8, 0].reduce(0) { $0 | Int((Double(a >> $1 & 255) * (1 - t) + Double(b >> $1 & 255) * t).rounded()) << $1 }
    }
    /// The colour, moved towards black or white only as far as needed to be read on the background.
    public func readable(_ c: Int, _ ratio: Double) -> Int {
        // On a mid-tone background only one of the two may be strong enough.
        var end = isDark ? 0xFFFFFF : 0
        if Self.contrast(end, background) < ratio, Self.contrast(0xFFFFFF - end, background) > Self.contrast(end, background) { end = 0xFFFFFF - end }
        for i in 0...20 { let m = Self.mix(c, end, Double(i) / 20); if Self.contrast(m, background) >= ratio { return m } }
        return end
    }
}

/// Which scheme to use in dark and in light mode. Written the way Ghostty writes it.
public struct ThemeSetting: Hashable, Sendable {
    public var dark: String, light: String
    /// Set for "system", "dark", "light" and "ghostty".
    public var word: String?
    public static let words = ["system", "dark", "light", "ghostty"]

    public init?(_ s: String) {
        let t = s.trimmed
        guard !t.isEmpty else { return nil }
        if Self.words.contains(t) { word = t; dark = ""; light = ""; return }
        if t.range(of: #"^(dark|light):"#, options: .regularExpression) != nil {
            var d = "", l = ""
            for part in t.split(separator: ",").map({ String($0).trimmed }) {
                if part.hasPrefix("dark:") { d = String(part.dropFirst(5)).trimmed } else if part.hasPrefix("light:") { l = String(part.dropFirst(6)).trimmed } else { return nil }
            }
            dark = d; light = l
        } else { dark = t; light = t }
    }
    public init(dark: String, light: String) { self.dark = dark; self.light = light }
    public var text: String {
        if let word { return word }
        if dark == light { return dark }
        return [dark.isEmpty ? nil : "dark:\(dark)", light.isEmpty ? nil : "light:\(light)"].compactMap { $0 }.joined(separator: ",")
    }
}
