import AppKit
import EnmaCore

/// The colours the interface uses, made from a terminal scheme or the built-in pair, Catppuccin Mocha and Latte.
/// The quiet text is Catppuccin's own Subtext 1, because anything fainter is lost over a bright window.
struct Palette: Hashable {
    var ground, text, soft, dim, blue, green, cyan, red, orange, magenta: Int
    static let light = Palette(ground: 0xEFF1F5, text: 0x4C4F69, soft: 0x56586E, dim: 0x5C5F77, blue: 0x1D61E9, green: 0x307820, cyan: 0x12757A, red: 0xD20F39, orange: 0x915C13, magenta: 0x984D84)
    static let dark = Palette(ground: 0x1E1E2E, text: 0xCDD6F4, soft: 0xC4CCE9, dim: 0xBAC2DE, blue: 0x89B4FA, green: 0xA6E3A1, cyan: 0x94E2D5, red: 0xF38BA8, orange: 0xF9E2AF, magenta: 0xF5C2E7)
}

extension Palette {
    /// Terminals show faint colours on purpose. Here every one is a label someone has to read, so it is strengthened where needed.
    init(_ s: Scheme) {
        func hue(_ i: Int) -> Int { s.readable(s.ansi[i], 4.5) }
        self.init(ground: s.background, text: s.readable(s.foreground, 7), soft: s.readable(Scheme.mix(s.foreground, s.background, 0.12), 6),
                  dim: s.readable(Scheme.mix(s.foreground, s.background, 0.35), 4.5),
                  blue: hue(4), green: hue(2), cyan: hue(6), red: hue(1), orange: hue(3), magenta: hue(5))
    }
}

extension Palette {
    /// Whichever of the two suits this ground, strengthened only when it could not be read as text.
    func accent(_ dark: Int, _ light: Int) -> Int {
        let s = Scheme(name: "", background: ground, foreground: text, ansi: [])
        return s.readable(s.isDark ? dark : light, 4.5)
    }
}

/// The palette for each mode, and the mode itself when the theme decides it.
struct Palettes: Hashable {
    var dark = Palette.dark, light = Palette.light
    var isDark: Bool?
}

extension Palettes {
    /// One theme for both modes brings its own lightness.
    init(_ s: Scheme) { let p = Palette(s); self.init(dark: p, light: p, isDark: s.isDark) }
}

@MainActor enum Themes {
    struct Entry: Identifiable, Hashable { let name: String, url: URL; var id: String { name } }
    nonisolated static let ghosttyID = "com.mitchellh.ghostty"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    /// What Enma starts with. Part of the app, because most Macs have no folder of themes.
    nonisolated static let standard = Scheme(name: "12-bit Rainbow", background: 0x040404, foreground: 0xFEFFFF,
        ansi: [0x000000, 0xA03050, 0x40D080, 0xE09040, 0x3060B0, 0x603090, 0x0090C0, 0xDBDED8,
               0x685656, 0xC06060, 0x90D050, 0xE0D000, 0x00B0C0, 0x801070, 0x20B0C0, 0xFFFFFF])
    /// Not a file. It only gives the built-in theme a place in the list.
    private static let standardURL = URL(string: "enma:standard")!
    private static var cache: [URL: Scheme?] = [standardURL: standard]

    static var folder: URL { Preferences.standardURL.deletingLastPathComponent().appendingPathComponent("themes") }
    static var downloaded: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Enma/Themes") }
    private static var ghosttyApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: ghosttyID) }
    static var hasGhostty: Bool { ghosttyApp != nil }

    /// Your own themes win over ones with the same name that came with something else.
    private static var folders: [URL] {
        [folder, home.appendingPathComponent(".config/ghostty/themes"), ghosttyApp?.appendingPathComponent("Contents/Resources/ghostty/themes"), downloaded].compactMap { $0 }
    }

    static func all() -> [Entry] {
        var seen = Set<String>(), out: [Entry] = []
        for f in folders {
            for u in (try? FileManager.default.contentsOfDirectory(at: f, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                let name = u.pathExtension == "json" ? u.deletingPathExtension().lastPathComponent : u.lastPathComponent
                if seen.insert(name.lowercased()).inserted { out.append(Entry(name: name, url: u)) }
            }
        }
        if seen.insert(standard.name.lowercased()).inserted { out.append(Entry(name: standard.name, url: standardURL)) }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func scheme(_ url: URL) -> Scheme? {
        if let known = cache[url] { return known }
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "", name = url.deletingPathExtension().lastPathComponent
        let s = url.pathExtension == "json" ? Scheme(windowsTerminal: text, name: name) : Scheme(ghostty: text, name: url.lastPathComponent)
        cache[url] = .some(s)
        return s
    }
    static func forget() { cache = [standardURL: standard] }

    static func scheme(named name: String) -> Scheme? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        for f in folders { for n in [name, name + ".json"] { if let s = scheme(f.appendingPathComponent(n)) { return s } } }
        return all().first { $0.name.lowercased() == name.lowercased() }.flatMap { scheme($0.url) }
    }

    /// Nil when a named theme cannot be found.
    static func palettes(_ text: String) -> Palettes? {
        guard var setting = ThemeSetting(text) else { return nil }
        switch setting.word {
        case "system": return Palettes()
        case "dark": return Palettes(isDark: true)
        case "light": return Palettes(isDark: false)
        case "ghostty":
            guard let named = ghosttyTheme() else { return hasGhostty ? Palettes() : nil }
            setting = named
        default: break
        }
        var out = Palettes()
        if !setting.dark.isEmpty { guard let s = scheme(named: setting.dark) else { return nil }; out.dark = Palette(s) }
        if !setting.light.isEmpty { guard let s = scheme(named: setting.light) else { return nil }; out.light = Palette(s) }
        // One theme for both modes brings its own lightness.
        if setting.dark == setting.light, let s = scheme(named: setting.dark) { out.isDark = s.isDark }
        return out
    }

    // MARK: Following Ghostty

    static var ghosttyFiles: [URL] {
        [home.appendingPathComponent(".config/ghostty/config"), home.appendingPathComponent(".config/ghostty/config.ghostty"),
         home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty/config"), home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty/config.ghostty")]
    }
    static var ghosttyStamp: [Date?] { ghosttyFiles.map { (try? FileManager.default.attributesOfItem(atPath: $0.resolvingSymlinksInPath().path))?[.modificationDate] as? Date } }
    private static func ghosttyTheme() -> ThemeSetting? {
        ghosttyFiles.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.compactMap { ConfigFile($0).value("theme") }.last.flatMap(ThemeSetting.init)
    }

    // MARK: Adding themes

    /// Only runs when the user asks for it.
    static func download() async throws -> Int {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: "https://terminalsplash.com/themes.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000 else { throw URLError(.badServerResponse) }
        let found = Scheme.terminalSplash(data)
        guard !found.isEmpty else { throw URLError(.cannotParseResponse) }
        try FileManager.default.createDirectory(at: downloaded, withIntermediateDirectories: true)
        for s in found where !s.name.isEmpty { try s.ghostty.write(to: downloaded.appendingPathComponent(s.name), atomically: true, encoding: .utf8) }
        forget()
        return found.count
    }

    /// From copied Windows Terminal JSON or a Ghostty theme. Returns its name.
    static func add(_ text: String) -> String? {
        guard let s = Scheme(windowsTerminal: text) ?? Scheme(ghostty: text, name: "Pasted theme") else { return nil }
        let base = Scheme.fileName(s.name)
        var name = base.isEmpty || ThemeSetting.words.contains(base) ? "Pasted theme" : base, n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { name = "\(base) \(n)"; n += 1 }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try s.ghostty.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        } catch { return nil }
        forget()
        return name
    }
}
