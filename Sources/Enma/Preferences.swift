import AppKit
import EnmaCore

/// Settings live in a text file. The Settings window edits that file, and edits made in an editor apply at once.
@MainActor final class Preferences: ObservableObject {
    var onChange: (() -> Void)?
    let url: URL
    /// Mistakes in the file, for Settings to show. The affected settings keep their defaults.
    @Published private(set) var problems: [String] = []

    @Published var maxItems = 500 { didSet { put("history-limit", "\(maxItems)") } }
    /// Zero keeps items until the count limit removes them.
    /// Only in the file, because few people need it.
    @Published private(set) var maxMegabytes = 500
    @Published var maxDays = 7 { didSet { put("history-days", "\(maxDays)") } }
    @Published var detectSecrets = true { didSet { put("hide-secrets", "\(detectSecrets)") } }
    /// Keeps what is copied from a password manager, always masked.
    @Published var keepPasswords = true { didSet { put("keep-passwords", "\(keepPasswords)") } }
    /// Touch ID before a hidden item is shown.
    @Published var askToSee = true { didSet { put("touch-id", "\(askToSee)") } }
    @Published var excluded: [String] = [] { didSet { putAll("ignore-app", excluded) } }
    @Published var readImages = true { didSet { put("read-images", "\(readImages)") } }
    @Published var copyScreenshots = true { didSet { put("copy-screenshots", "\(copyScreenshots)") } }
    /// Pastes the path of a copied file instead of the file.
    @Published var filesAsPath = false { didSet { put("files-as-path", "\(filesAsPath)") } }
    /// On, a paste is fitted to the app it lands in. Off, it is exactly what was copied, and Tab fits it on request.
    @Published var smartPaste = true { didSet { put("smart-paste", "\(smartPaste)") } }
    /// Leaves keys and passwords out of a paste when they sit inside longer text.
    @Published var leaveOutKeys = true { didSet { put("leave-out-keys", "\(leaveOutKeys)") } }
    @Published var vimKeys = false { didSet { put("vim-keys", "\(vimKeys)") } }
    /// How long the opening key is held before it marks, in milliseconds. Zero turns marking off.
    @Published var markDelay = 180 { didSet { put("mark-delay", "\(markDelay)") } }
    @Published var shiftGoesBack = true { didSet { put("shift-goes-back", "\(shiftGoesBack)") } }
    @Published var prompts = SavedPrompt.starters { didSet { let l = prompts.compactMap(\.line); putAll("prompt", prompts.isEmpty ? ["none"] : l) } }
    /// Names of the user's shortcuts to offer in the tools list.
    @Published var shortcuts: [String] = [] { didSet { putAll("shortcut", shortcuts) } }
    @Published var pictureShortcuts: [String] = [] { didSet { putAll("picture-shortcut", pictureShortcuts) } }
    /// Commands to offer in the tools list. Each gets the item as its input.
    @Published var pipes: [String] = [] { didSet { putAll("pipe", pipes) } }
    @Published var openKey = "option+v" { didSet { put("open-key", openKey) } }
    /// Empty turns the key off.
    @Published var scratchpadKey = "control+option+n" { didSet { put("scratchpad-key", scratchpadKey.isEmpty ? "none" : scratchpadKey) } }
    /// Empty keeps the page in Enma's own folder.
    @Published var scratchpadFile = "" { didSet { put("scratchpad-file", scratchpadFile) } }
    @Published var scratchpadVim = false { didSet { put("scratchpad-vim", "\(scratchpadVim)") } }
    /// Gets and installs new versions without asking.
    @Published var autoUpdate = true { didSet { put("auto-update", "\(autoUpdate)") } }
    @Published var showMenuIcon = true { didSet { put("menu-bar-icon", "\(showMenuIcon)") } }
    @Published var look = Look() {
        didSet {
            if look.theme != oldValue.theme, !loading, let p = Themes.palettes(look.theme) { look.palettes = p }
            Look.now = look
            guard look != oldValue else { return }
            for (key, value) in Self.lines(look) where Self.lines(oldValue)[key] != value { put(key, value) }
        }
    }
    /// Not saved, so a forgotten pause ends with the next launch.
    @Published var paused = false

    /// Everything copied in these is treated as a password, even without a mark.
    nonisolated static let passwordApps: Set<String> = ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                                  "com.apple.Passwords", "com.apple.keychainaccess", "com.dashlane.dashlanephonefinal",
                                  "org.keepassxc.keepassxc"]

    static var standardURL: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("enma/config")
    }

    /// The real settings use a page people can find. Any other settings file, as in tests, must never touch that page.
    var standardPad: String { url == Self.standardURL.resolvingSymlinksInPath() ? "~/Documents/Scratchpad.md" : "" }

    private var file = ConfigFile("")
    private var loading = false
    private var stamp: Date?
    private var ghosttyStamp: [Date?] = []
    private var watcher: FolderWatcher?

    init(url: URL) {
        // Written through a link rather than over it, for people who keep their settings in a dotfiles folder.
        self.url = url.resolvingSymlinksInPath()
        if !FileManager.default.fileExists(atPath: self.url.path) {
            file = ConfigFile(Self.template)
            write()
        }
        load()
        // Folders rather than files, because editors often save by replacing the file.
        watcher = FolderWatcher([self.url.deletingLastPathComponent()] + Themes.ghosttyFiles.map { $0.resolvingSymlinksInPath().deletingLastPathComponent() }) { [weak self] in self?.reloadIfChanged() }
    }

    var retention: Retention {
        Retention(maxItems: maxItems, maxAge: maxDays > 0 ? Double(maxDays) * 86_400 : nil, maxBytes: maxMegabytes << 20)
    }

    // MARK: File

    private var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    /// Also called when the ring opens, in case a folder appeared after launch.
    func reloadIfChanged() {
        let ghostty = look.theme == "ghostty" && Themes.ghosttyStamp != ghosttyStamp
        guard let now = modified, now != stamp || ghostty else { return }
        load()
        onChange?()
    }

    private func load() {
        stamp = modified
        ghosttyStamp = Themes.ghosttyStamp
        Themes.forget()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { problems = ["The config file cannot be read."]; return }
        file = ConfigFile(text)
        var bad = file.malformed.map { "line \($0): expected key = value" }
        var known = Set<String>()
        func read<T>(_ key: String, _ standard: T, _ expected: String, _ parse: (String) -> T?) -> T {
            known.insert(key)
            guard let e = file.entries.last(where: { $0.key == key }) else { return standard }
            if let v = parse(e.value) { return v }
            bad.append("line \(e.line): \(key) must be \(expected)")
            return standard
        }
        func flag(_ key: String, _ standard: Bool) -> Bool { read(key, standard, "true or false") { Bool($0) } }
        func number(_ key: String, _ standard: Int, _ range: ClosedRange<Int>) -> Int {
            read(key, standard, "from \(range.lowerBound) to \(range.upperBound)") { Int($0).flatMap { range.contains($0) ? $0 : nil } }
        }
        func choice<C: RawRepresentable & CaseIterable>(_ key: String, _ standard: C) -> C where C.RawValue == String {
            read(key, standard, C.allCases.map(\.rawValue).joined(separator: ", ")) { C(rawValue: $0) }
        }
        loading = true
        maxItems = number("history-limit", 500, 10...5000)
        maxMegabytes = number("history-size", 500, 100...100_000)
        maxDays = number("history-days", 7, 0...3650)
        detectSecrets = flag("hide-secrets", true)
        keepPasswords = flag("keep-passwords", true)
        askToSee = flag("touch-id", true)
        readImages = flag("read-images", true)
        copyScreenshots = flag("copy-screenshots", true)
        smartPaste = flag("smart-paste", true)
        filesAsPath = flag("files-as-path", false)
        leaveOutKeys = flag("leave-out-keys", true)
        vimKeys = flag("vim-keys", false)
        shiftGoesBack = flag("shift-goes-back", true)
        markDelay = read("mark-delay", 180, "0, or from 100 to 3000") { Int($0).flatMap { $0 == 0 || (100...3000).contains($0) ? $0 : nil } }
        let asked = file.entries.filter { $0.key == "prompt" }
        prompts = asked.isEmpty ? SavedPrompt.starters : asked.compactMap { e in
            if e.value == "none" { return nil }
            if let p = SavedPrompt(e.value) { return p }
            bad.append("line \(e.line): prompt must be a name, a colon, and what to do")
            return nil
        }
        showMenuIcon = flag("menu-bar-icon", true)
        autoUpdate = flag("auto-update", true)
        openKey = read("open-key", "option+v", "a key such as option+v or command+v, and not one the list uses") { KeyCombo(opening: $0) != nil ? $0 : nil }
        KeyCombo.open = KeyCombo(opening: openKey)!
        scratchpadKey = read("scratchpad-key", "control+option+n", "a key such as control+option+n, not the one that opens the list, or none") { $0 == "none" ? "" : KeyCombo($0).map { $0 != .open } == true ? $0 : nil }
        scratchpadFile = read("scratchpad-file", standardPad, "the path of a file") { v in
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: (v as NSString).expandingTildeInPath, isDirectory: &folder) && folder.boolValue ? nil : v
        }
        scratchpadVim = flag("scratchpad-vim", false)
        let theme = read("theme", Look().theme, "system, dark, light, ghostty or an installed theme") { Themes.palettes($0) != nil ? $0 : nil }
        known.formUnion(["ignore-app", "shortcut", "picture-shortcut", "pipe", "prompt"])
        pipes = file.values("pipe")
        shortcuts = file.values("shortcut")
        pictureShortcuts = file.values("picture-shortcut")
        excluded = file.values("ignore-app").filter { $0 != "none" }
        look = Look(
            theme: theme,
            accent: read("accent", Look().accent, "a colour name or #RRGGBB") { Look.color($0) != nil ? $0 : nil },
            opacity: read("background-opacity", Look().opacity, "from 0 to 1") { Double($0).flatMap { (0...1).contains($0) ? $0 : nil } },
            blur: read("background-blur", Look().blur, "glass, clear, blur or none") { Self.blur($0) },
            fontFamily: read("font-family", "", "an installed font") { $0.isEmpty || NSFontManager.shared.availableMembers(ofFontFamily: $0) != nil ? $0 : nil },
            fontSize: read("font-size", 12, "from 10 to 18") { Double($0).flatMap { (10...18).contains($0) ? $0 : nil } },
            rows: number("rows", 8, 3...16),
            position: choice("position", .center), opening: choice("open-as", Look().opening), appIcons: flag("app-icons", true), hints: flag("key-hints", true),
            palettes: Themes.palettes(theme) ?? Palettes())
        loading = false
        for e in file.entries where !known.contains(e.key) { bad.append("line \(e.line): unknown setting \(e.key)") }
        problems = bad
    }

    /// Also takes Ghostty's own values.
    private static func blur(_ s: String) -> Look.Blur? {
        ["true": .blur, "false": .none, "0": .none, "macos-glass-regular": .glass, "macos-glass-clear": .clear][s] ?? Look.Blur(rawValue: s) ?? (Int(s).map { $0 > 0 } == true ? .blur : nil)
    }

    private static func lines(_ l: Look) -> [String: String] {
        ["theme": l.theme, "background-blur": l.blur.rawValue, "accent": l.accent, "background-opacity": String(format: "%.2f", l.opacity), "font-family": l.fontFamily,
         "font-size": String(format: "%g", l.fontSize), "rows": "\(l.rows)", "position": l.position.rawValue, "open-as": l.opening.rawValue, "app-icons": "\(l.appIcons)", "key-hints": "\(l.hints)"]
    }

    private func put(_ key: String, _ value: String) { change { $0.set(key, value) } }
    private func putAll(_ key: String, _ values: [String]) { change { $0.set(key, all: values) } }

    private func change(_ edit: (inout ConfigFile) -> Void) {
        guard !loading else { return }
        // Picks up an edit made in the last second, so it is not overwritten.
        if modified != stamp, let text = try? String(contentsOf: url, encoding: .utf8) { file = ConfigFile(text) }
        edit(&file)
        if let k = KeyCombo(opening: openKey) { KeyCombo.open = k }
        write()
        onChange?()
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            stamp = modified
        } catch { problems = ["The config file cannot be saved: \(error.localizedDescription)"] }
    }

    private static let template = """
    # Enma settings. Changes apply as soon as you save this file.
    # The Settings window edits this same file and keeps your comments.
    # Remove the "#" in front of a setting to change it. The values shown are the defaults.

    # Look
    # theme = 12-bit Rainbow    any theme name, dark:one,light:two, system, dark or light (Catppuccin),
    #                           or ghostty (follows your terminal)
    # Themes: put Ghostty theme files or Windows Terminal .json files in the "themes" folder beside this file.
    # accent = blue             blue, cyan, green, lime, amber, orange, red, pink or #RRGGBB
    # background-opacity = 0.75 0 is clear glass, 1 is solid
    # background-blur = clear   glass, clear, blur, none
    # font-family =             any installed font, empty for the default
    # font-size = 12            10 to 18
    # rows = 8                  3 to 16
    # app-icons = true
    # key-hints = true          the row of keys under the list

    # Opening
    # open-key = option+v       hold it, tap the last key to move, let go to paste. control+v, command+v and others work too.
    #                           With command+v a quick press still pastes as always. Keep it down to see the list
    # position = center         center, pointer
    # open-as = peek            peek is a small wheel, and a key such as space or x opens the list. Or list

    # Pasting
    # smart-paste = true        fits every paste to the app it lands in. false waits until you press tab
    # files-as-path = false     true pastes the path of a copied file. Off, it pastes the file. Press d for the other
    # copy-screenshots = true

    # Shortcuts to show under X. Each must take input and give something back. Settings can check that for you.
    # shortcut = My Text Shortcut
    # picture-shortcut = My Picture Shortcut

    # Repeat this line for each command to show under X. It gets the item as input, and what it prints is pasted.
    # pipe = jq .

    # Your own requests for the on-device AI, shown first under A. Repeat the line for each, or use "none".
    # Put "!" after the name to paste the answer without looking at it first.
    # prompt = Slack ready: Make this a clear, friendly Slack message. Keep every fact.

    # Keys
    # vim-keys = false          h j k l move like the arrow keys
    # shift-goes-back = true    shift with a key such as v or x moves up instead of down
    # mark-delay = 180          milliseconds to hold v before it marks items, 100 to 3000. 0 turns marking off, also for m

    # Scratchpad
    # scratchpad-key = control+option+n     or none
    # scratchpad-file = ~/Documents/Scratchpad.md     any path, for example in an Obsidian or iCloud folder
    # scratchpad-vim = false        Vim's modes and commands in the scratchpad

    # History
    # history-limit = 500       10 to 5000
    # history-size = 500        MB for all items that are not pinned. The oldest go first
    # history-days = 7          0 keeps items until the limit is reached
    # read-images = true        lets search find words in pictures

    # Privacy
    # hide-secrets = true       masks an item that is a password or code
    # leave-out-keys = true     leaves out keys and passwords found inside longer text. Press u in the list to keep one.
    # keep-passwords = true     keeps what you copy from a password manager, always masked. false never saves it
    # touch-id = true           asks for Touch ID, or the Mac's password, before it shows a hidden item
    # Repeat this line for each app nothing is saved from.
    # ignore-app = com.example.app

    # Other
    # menu-bar-icon = true
    # auto-update = true        gets new versions from GitHub, and installs them while you are away from the Mac

    """
}
