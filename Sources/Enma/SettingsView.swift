import Combine
import EnmaCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    enum Page: String, CaseIterable {
        case general, look, apps, history, privacy, prompts, snippets, shortcuts, commands, keys
        var symbol: String {
            switch self {
            case .general: "switch.2"
            case .look: "paintbrush"
            case .apps: "square.grid.2x2"
            case .history: "clock.arrow.circlepath"
            case .privacy: "hand.raised"
            case .prompts: "sparkles"
            case .snippets: "text.quote"
            case .shortcuts: "square.2.layers.3d"
            case .commands: "terminal"
            case .keys: "command"
            }
        }
    }
    static let size = CGSize(width: 660, height: 484)

    @ObservedObject var prefs: Preferences
    @ObservedObject var snippets: SnippetStore
    @ObservedObject private var usage = Usage.shared
    @ObservedObject var updater: Updater
    var canUpdate = Updater.isPossible
    let installUpdate: () -> Void
    let clear: () -> Void
    let importMaccy: () async -> String
    let quit: () -> Void
    @State var page = Page.general
    @State private var importNote: String?
    @State private var importing = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var editing: UUID?
    @State private var trusted = AXIsProcessTrusted()
    @State private var clipboard = ClipboardAccess.of(.general)
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 168)
            Ink.text.opacity(0.12).frame(width: 1).padding(.vertical, 14)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("❯").foregroundStyle(Ink.accent)
                    Text(page.rawValue)
                }
                .font(Ink.mono(15, .semibold)).frame(height: 50)
                .accessibilityAddTraits(.isHeader)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 18)
                }
                Credit()
            }
            .padding(.horizontal, 24)
        }
        .font(Ink.mono(12))
        .foregroundStyle(Ink.text)
        .tint(Ink.accent)
        .frame(width: Self.size.width, height: Self.size.height)
        .modifier(GlassGround())
        .id(prefs.look)
        .ignoresSafeArea()
        .onReceive(tick) { _ in trusted = AXIsProcessTrusted(); clipboard = .of(.general) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
            ForEach(Page.allCases, id: \.self) { p in
                Button { page = p } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(p == page ? Ink.accent : Ink.dim)
                        Text(p.rawValue).foregroundStyle(p == page ? Ink.text : Ink.dim)
                    }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(p == page ? .isSelected : [])
            }
            }
            .background(alignment: .top) {
                let i = Page.allCases.firstIndex(of: page) ?? 0
                RingView.highlight.fill(Ink.accent.opacity(0.36)).overlay(RingView.highlight.strokeBorder(Ink.accent.opacity(0.35), lineWidth: 0.5))
                    .frame(height: 32).offset(y: CGFloat(i) * 32)
                    .animation(still ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: page)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                Button(prefs.paused ? "resume capture" : "pause capture") { prefs.paused.toggle() }
                Button("quit enma", action: quit)
            }
            .buttonStyle(GlassButton())
        }
        .padding(.top, 50).padding(.horizontal, 12).padding(.bottom, 16)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: general
        case .look: look
        case .apps: AppsPage()
        case .history: history
        case .privacy: privacy
        case .prompts: promptList
        case .snippets: snippetList
        case .shortcuts: ShortcutsPage(prefs: prefs)
        case .commands: CommandsPage(prefs: prefs)
        case .keys: keys
        }
    }

    private var openKey: Binding<String> {
        Binding(get: { openKeys.first { KeyCombo($0.0) == KeyCombo(prefs.openKey) }?.0 ?? prefs.openKey }, set: { prefs.openKey = $0 })
    }
    private var openKeys: [(String, String)] {
        var keys = [("option+v", "⌥V"), ("control+v", "⌃V"), ("command+v", "⌘V")]
        if let own = KeyCombo(prefs.openKey), !keys.contains(where: { KeyCombo($0.0) == own }) { keys.append((prefs.openKey, own.label)) }
        return keys
    }
    private var openKeyNote: String {
        switch KeyCombo(prefs.openKey)?.label {
        case "⌘V": "A quick ⌘V pastes as always. Keep ⌘ down to see the list."
        case "⌃V": "Terminals and Vim use ⌃V too, and will not get it."
        default: "Any other key can be set as open-key in the config file."
        }
    }

    @ViewBuilder private var general: some View {
        row("Accessibility access", trusted ? "On. Enma can see \(KeyCombo.open.label) and paste for you." : "Needed to see \(KeyCombo.open.label) and to paste for you.") {
            if trusted {
                Image(systemName: "checkmark").foregroundStyle(Ink.green).accessibilityLabel("On")
            } else {
                Button("allow access") {
                    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
                }
                .buttonStyle(GlassButton(prominent: true))
            }
        }
        if clipboard != .fine {
            row("Clipboard access", clipboard == .denied ? "macOS blocks it, so nothing you copy is saved. Choose Allow for Enma." : "macOS asks about each copy. Choose Allow for Enma to stop that.") {
                Button("open settings") { ClipboardAccess.openSettings() }.buttonStyle(GlassButton(prominent: true))
            }
        }
        row("Open with", openKeyNote) { Choices(options: openKeys, value: openKey) }
        toggle("Open at login", loginError, Binding(get: { atLogin }, set: setLogin))
        toggle("Always fit pastes to the app", prefs.smartPaste ? "Formatted text in Slack and Mail, quoted paths in a terminal, tables in a spreadsheet. Press tab for exactly what you copied." : "Off, you paste exactly what you copied, and tab fits it: formatted text in Slack and Mail, quoted paths in a terminal, tables in a spreadsheet.", $prefs.smartPaste)
        toggle("Paste files as their path", prefs.filesAsPath ? "Press D on a file to paste the file itself." : "Off, you paste the file. Press D on it for the path, name, extension or folder.", $prefs.filesAsPath)
        row("Scratchpad", (prefs.scratchpadFile.isEmpty ? "One page that is always there." : prefs.scratchpadFile) + (KeyCombo(prefs.scratchpadKey).map { " Open it with \($0.label)." } ?? "")) {
            HStack(spacing: 8) {
                if prefs.scratchpadFile != prefs.standardPad { Button("reset") { prefs.scratchpadFile = prefs.standardPad }.buttonStyle(GlassButton()) }
                Button("choose file…", action: choosePad).buttonStyle(GlassButton())
            }
        }
        toggle("Vim in the scratchpad", "It opens in normal mode. Press i to write, and :q to close.", $prefs.scratchpadVim)
        toggle("Copy new screenshots", "Each screenshot goes on the clipboard. The file stays where macOS saved it.", $prefs.copyScreenshots)
        toggle("Menu bar icon", "Without it, open Enma again to return here.", $prefs.showMenuIcon)
        if canUpdate { updates }
        config
    }

    private var updateNote: String {
        switch updater.state {
        case .idle: prefs.autoUpdate ? "Looks on GitHub once a day, and installs while you are away from the Mac." : "Off, Enma only looks when you ask."
        case .checking: "Looking…"
        case .current: "This is the newest version."
        case .downloading(let v): "Getting \(v)…"
        case .ready(let v): "Enma \(v) is ready. Installing reopens Enma, which takes a second."
        case .failed(let why): why
        }
    }

    @ViewBuilder private var updates: some View {
        toggle("Update by itself", updateNote, $prefs.autoUpdate)
        row("New version") {
            HStack(spacing: 8) {
                if case .failed = updater.state { Button("open download page") { NSWorkspace.shared.open(Updater.page) }.buttonStyle(GlassButton()) }
                if case .ready = updater.state { Button("install and reopen", action: installUpdate).buttonStyle(GlassButton(prominent: true)) } else {
                    Button("look now") { Task { await updater.check() } }.buttonStyle(GlassButton())
                }
            }
        }
    }

    @ViewBuilder private var config: some View {
        row("Config file", (prefs.url.path as NSString).abbreviatingWithTildeInPath) {
            HStack(spacing: 8) {
                Button("show") { NSWorkspace.shared.activateFileViewerSelecting([prefs.url]) }.buttonStyle(GlassButton())
                Button("edit") {
                    let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
                    if let editor { NSWorkspace.shared.open([prefs.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) }
                }
                .buttonStyle(GlassButton())
            }
        }
        ForEach(prefs.problems, id: \.self) { Text($0).font(Ink.mono(11)).foregroundStyle(Ink.orange).padding(.top, 6) }
    }

    @ViewBuilder private var look: some View {
        ThemePicker(prefs: prefs)
        row("Accent") {
            HStack(spacing: 8) {
                ForEach(Look.accents.map(\.name), id: \.self) { a in
                    Button { prefs.look.accent = a } label: {
                        Circle().fill(Look.color(a) ?? .clear).frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Ink.text, lineWidth: a == prefs.look.accent ? 2 : 0).padding(-3))
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(a).accessibilityAddTraits(a == prefs.look.accent ? .isSelected : [])
                }
            }
        }
        row("Background", prefs.look.blur == .none ? "No blur. Text can be hard to read over a busy window." : nil) {
            Choices(options: Look.Blur.allCases.map { ($0, $0.rawValue) }, value: $prefs.look.blur)
        }
        row("Opacity") {
            HStack(spacing: 10) {
                Slider(value: $prefs.look.opacity, in: 0...1, step: 0.05).frame(width: 170).controlSize(.small).accessibilityLabel("Opacity")
                Text("\(Int((prefs.look.opacity * 100).rounded()))%").foregroundStyle(Ink.dim).frame(width: 40, alignment: .trailing)
            }
        }
        row("Text size") { Choices(options: [(11, "S"), (12, "M"), (13.5, "L"), (15, "XL")], value: $prefs.look.fontSize) }
        row("Font") {
            Menu(prefs.look.fontFamily.isEmpty ? (Ink.standardFamily ?? "System Mono") : prefs.look.fontFamily) {
                Button("Default") { prefs.look.fontFamily = "" }
                Divider()
                ForEach(Self.monospaced, id: \.self) { f in Button(f) { prefs.look.fontFamily = f } }
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        row("Rows") { Choices(options: [(6, "6"), (8, "8"), (10, "10"), (12, "12")], value: $prefs.look.rows) }
        row("Opens", prefs.look.position == .center ? nil : "Beside the mouse pointer.") { Choices(options: [(Look.Position.center, "in the centre"), (.pointer, "at the pointer")], value: $prefs.look.position) }
        row("First view", prefs.look.opening == .peek ? "A small wheel with three copies. It stays until you press another key, such as space or x, which opens the list." : nil) {
            Choices(options: [(Look.Opening.list, "list"), (.peek, "wheel")], value: $prefs.look.opening)
        }
        toggle("App icons on rows", nil, $prefs.look.appIcons)
        toggle("Key hints", "The row under the list. Press ? in the list to see every key.", $prefs.look.hints)
    }

    private static let monospaced: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName }.filter { !$0.hasPrefix(".") }).sorted()
    }()

    @ViewBuilder private var history: some View {
        row("Keep", "Pinned items are always kept. The rest take up to \(prefs.maxMegabytes) MB.") { Choices(options: [(100, "100"), (250, "250"), (500, "500"), (1000, "1000")], value: $prefs.maxItems) }
        row("Delete after") { Choices(options: [(1, "1d"), (7, "7d"), (30, "30d"), (90, "90d"), (0, "never")], value: $prefs.maxDays) }
        toggle("Read text in images", "Lets search find words inside pictures. Runs on this Mac.", $prefs.readImages)
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: MaccyImport.bundleID) != nil || importNote != nil {
            row("Import from Maccy", importNote ?? "Brings its copies and pins here. Maccy keeps its own. macOS asks first.") {
                Button(importing ? "importing…" : "import") {
                    importing = true
                    Task { importNote = await importMaccy(); importing = false }
                }
                .buttonStyle(GlassButton()).disabled(importing)
            }
        }
        row("Clear history", "Also empties the Mac's clipboard. Pinned items stay. In the list, press \(KeyCombo.open.clearing.symbol)⌫.") { Button("clear…", action: clear).buttonStyle(GlassButton(danger: true)) }
    }

    @ViewBuilder private var privacy: some View {
        toggle("Hide likely passwords and codes", "They still paste, and are deleted 12 hours after you last used them unless pinned.", $prefs.detectSecrets)
        toggle("Keep passwords from password managers", prefs.keepPasswords ? "Encrypted and always hidden. To look at one, press D on it and choose See it." : "Nothing copied from a password manager is saved.", $prefs.keepPasswords)
        toggle("Touch ID to see a password", prefs.askToSee ? "Asked each time you choose See it. Without Touch ID, your Mac's password. Pasting never asks." : "See it shows a password at once.", $prefs.askToSee)
        toggle("Leave keys out of pastes", "When a key or password sits inside longer text. One copied by itself pastes as it is. Press u in the list to keep it.", $prefs.leaveOutKeys)
        if usage.isAvailable {
            toggle("Share usage counts", "Which features you use and roughly how often, once a day, under a random number that changes every month. Never what you copy, or from where.", Binding(get: { usage.isOn }, set: { usage.answer($0) }))
            if usage.isOn {
                row("What is sent", usage.preview) { EmptyView() }
            }
        }
        row("Never copy from", "Nothing copied in these apps is saved.") { Button("add app…", action: addApp).buttonStyle(GlassButton()) }
        ForEach(prefs.excluded, id: \.self) { id in
            HStack {
                Text(name(id)).foregroundStyle(Ink.dim).lineLimit(1)
                Spacer()
                Button { prefs.excluded.removeAll { $0 == id } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Ink.dim).accessibilityLabel("Remove \(name(id))")
            }
            .padding(.leading, 12).frame(height: 28)
        }
    }

    @ViewBuilder private var promptList: some View {
        row("Your own requests", Assistant.unavailable ?? "Hold \(KeyCombo.open.modifiers), tap \(KeyCombo.open.name.uppercased()), then A. Runs on this Mac, on the selected item or all marked ones. Sums are worked out exactly first.") {
            Button("new") {
                let p = SavedPrompt(name: "New prompt", instruction: "")
                prefs.prompts.append(p)
                editing = p.id
            }
            .buttonStyle(GlassButton(prominent: true))
        }
        ForEach($prefs.prompts) { $p in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button { editing = editing == p.id ? nil : p.id } label: {
                        HStack(spacing: 10) {
                            Text(p.name.isEmpty ? "Untitled" : p.name).lineLimit(1).layoutPriority(1)
                            Text(p.instruction.isEmpty ? "say what to do" : p.instruction).foregroundStyle(p.instruction.isEmpty ? Ink.orange : Ink.dim).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { let id = p.id; DispatchQueue.main.async { prefs.prompts.removeAll { $0.id == id } } } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Ink.dim).accessibilityLabel("Delete \(p.name)")
                }
                if editing == p.id {
                    TextField("name", text: $p.name).textFieldStyle(.plain).modifier(Well())
                    TextEditor(text: $p.instruction).scrollContentBackground(.hidden).font(Ink.mono(12)).frame(height: 72).modifier(Well())
                    toggle("Paste straight away", "Without showing the answer first.", $p.direct)
                }
            }
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
        }
    }

    @ViewBuilder private var snippetList: some View {
        row("Text you paste often", "Hold \(KeyCombo.open.modifiers), tap \(KeyCombo.open.name.uppercased()), then S. {date}, {time} and {clipboard} are filled in.") {
            Button("new") {
                let s = Snippet(name: "New snippet", text: "")
                snippets.all.append(s)
                editing = s.id
            }
            .buttonStyle(GlassButton(prominent: true))
        }
        if snippets.saveFailed { Text("Snippets could not be saved.").foregroundStyle(Ink.red).padding(.vertical, 8) }
        ForEach($snippets.all) { $s in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button { editing = editing == s.id ? nil : s.id } label: {
                        HStack(spacing: 10) {
                            Text(s.name.isEmpty ? "Untitled" : s.name).lineLimit(1)
                            Text(s.text.replacingOccurrences(of: "\n", with: " ⏎ ")).foregroundStyle(Ink.dim).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { let id = s.id; DispatchQueue.main.async { snippets.all.removeAll { $0.id == id } } } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Ink.dim).accessibilityLabel("Delete \(s.name)")
                }
                if editing == s.id {
                    TextField("name", text: $s.name).textFieldStyle(.plain).modifier(Well())
                    TextEditor(text: $s.text).scrollContentBackground(.hidden).font(Ink.mono(12)).frame(height: 96).modifier(Well())
                }
            }
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
        }
    }

    @ViewBuilder private var keys: some View {
        Text("Hold \(KeyCombo.open.modifiers) and tap \(KeyCombo.open.name.uppercased()) to open. Release \(KeyCombo.open.modifiers) to paste.").foregroundStyle(Ink.dim)
        row("Mark several", "Seconds to hold \(KeyCombo.open.name.uppercased()) before it marks items to paste together. Off also turns off M.") {
            Choices(options: [(0, "off"), (180, "0.2"), (400, "0.4"), (600, "0.6"), (1000, "1")], value: $prefs.markDelay)
        }
        toggle("Shift goes back", "⇧V, ⇧X, ⇧A and so on move up through their list.", $prefs.shiftGoesBack)
        toggle("Vim keys", "h j k l move like the arrow keys. In a window with a text field, use ⌃J and ⌃K.", $prefs.vimKeys).padding(.bottom, 10)
        ForEach(KeyList.all, id: \.key) { k, _, label in
            HStack(spacing: 0) {
                HStack(spacing: 4) { ForEach(Array(k.split(separator: " ").enumerated()), id: \.offset) { KeyCap(String($1)) } }.frame(width: 130, alignment: .leading)
                Text(label)
            }
            .frame(height: 22)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Pieces

    private func row(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let detail { Text(detail).font(Ink.mono(11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
    }

    private func toggle(_ title: String, _ detail: String?, _ on: Binding<Bool>) -> some View {
        row(title, detail) { Toggle(title, isOn: on).labelsHidden().toggleStyle(GlassToggle()) }
    }

    private func name(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .map { (FileManager.default.displayName(atPath: $0.path) as NSString).deletingPathExtension } ?? id
    }

    private func choosePad() {
        let save = NSSavePanel()
        save.title = "Scratchpad file"
        save.message = "Choose where to keep the page. An existing file is used as it is."
        save.nameFieldStringValue = "Scratchpad.md"
        save.prompt = "Use"
        guard save.runModal() == .OK, let url = save.url else { return }
        prefs.scratchpadFile = (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func addApp() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.application]
        open.directoryURL = URL(fileURLWithPath: "/Applications")
        guard open.runModal() == .OK, let url = open.url, let id = Bundle(url: url)?.bundleIdentifier,
              !prefs.excluded.contains(id) else { return }
        prefs.excluded.append(id)
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = "Could not change this: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

struct Well: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(8).background(Ink.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct GlassButton: ButtonStyle {
    var prominent = false
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(danger ? Ink.red : Ink.text)
            .padding(.horizontal, 12).frame(height: 28)
            .background((prominent ? Ink.accent.opacity(0.55) : Ink.text.opacity(0.09)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

private struct GlassToggle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? Ink.accent : Ink.text.opacity(0.16)).frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(configuration.isOn ? Ink.ground : Ink.text.opacity(0.75)).frame(width: 16, height: 16).padding(3)
                }
                .contentShape(Rectangle())
                .animation(still ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Who made it, on every page of Settings and nowhere else.
struct Credit: View {
    private func link(_ title: String, _ url: URL) -> some View {
        Button(title) { NSWorkspace.shared.open(url) }
            .buttonStyle(.plain).foregroundStyle(Ink.soft)
            .onHover { if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            .accessibilityAddTraits(.isLink)
    }
    var body: some View {
        HStack(spacing: 0) {
            // Reads like a command and its answer, as the rest of the app does.
            Text("❯ ").foregroundStyle(Ink.accent)
            Text("enma --author  ")
            link("rajesh pandey", URL(string: "https://github.com/RajeshPandey057")!)
            Spacer(minLength: 0)
            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
            if let u = Contact.email ?? Contact.issue { Text("  "); link("feedback", u) }
            if let u = Contact.donate { Text("  "); link("donate", u) }
            if let u = Contact.website { Text("  "); link("website", u) }
        }
        .font(Ink.mono(10.5)).foregroundStyle(Ink.dim)
        .frame(height: 36)
        .overlay(alignment: .top) { Ink.text.opacity(0.08).frame(height: 1) }
    }
}

struct Choices<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var value: Value
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { v, label in
                Button { value = v } label: {
                    Text(label).foregroundStyle(v == value ? Ink.text : Ink.dim)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(v == value ? Ink.accent.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(v == value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Ink.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
