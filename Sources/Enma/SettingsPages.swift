import EnmaCore
import SwiftUI

/// The theme list with a live sample of each theme's colours.
struct ThemePicker: View {
    @ObservedObject var prefs: Preferences
    enum Slot: String, CaseIterable { case always, dark, light }
    // Kept outside the view, because choosing a theme rebuilds the whole window.
    @MainActor private final class Memory { static var search = "", slot = Slot.always, note: String? }
    @State private var search = Memory.search
    @State private var slot = Memory.slot
    @State private var all: [Themes.Entry] = []
    @State private var note = Memory.note
    @State private var loading = false

    private var setting: ThemeSetting { ThemeSetting(prefs.look.theme) ?? ThemeSetting("system")! }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Theme")
                Spacer()
                Choices(options: ThemeSetting.words.filter { $0 != "ghostty" || Themes.hasGhostty }.map { ($0, $0) },
                        value: Binding(get: { setting.word ?? "" }, set: { prefs.look.theme = $0 }))
            }
            Text(setting.word == "ghostty" ? "Uses the theme from your Ghostty config, and changes with it." : setting.word == nil ? "Using \(setting.text)" : "Catppuccin. Or pick from \(all.count) terminal themes.")
                .font(Ink.mono(11)).foregroundStyle(Ink.dim).lineLimit(1)
            HStack(spacing: 8) {
                TextField("search themes", text: $search, prompt: Text("")).textFieldStyle(.plain)
                    // Drawn here because the system hint is too dark on tinted glass.
                    .background(alignment: .leading) { if search.isEmpty { Text("search themes").foregroundStyle(Ink.dim).allowsHitTesting(false).accessibilityHidden(true) } }.modifier(Well()).onChange(of: search) { Memory.search = search }
                Choices(options: Slot.allCases.map { ($0, $0 == .always ? "always" : "in \($0.rawValue)") }, value: $slot).onChange(of: slot) { Memory.slot = slot }
            }
            let shown = all.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { e in if let s = Themes.scheme(e.url) { sample(e.name, s) } }
                        if shown.isEmpty { Text(all.isEmpty ? "No themes on this Mac yet." : "No theme with that name.").foregroundStyle(Ink.dim).padding(10) }
                    }
                    .padding(4)
                }
                .onAppear {
                    all = Themes.all()
                    let current = slot == .light ? setting.light : setting.dark
                    DispatchQueue.main.async { proxy.scrollTo(current, anchor: .center) }
                }
            }
            .frame(height: 168)
            .background(Ink.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                Button(loading ? "getting themes…" : "get themes from terminalsplash.com", action: download).disabled(loading)
                Button("add copied theme") {
                    if let name = NSPasteboard.general.string(forType: .string).flatMap(Themes.add) { all = Themes.all(); say("Added \(name)"); choose(name) } else { say("Copy a Windows Terminal or Ghostty theme first.") }
                }
            }
            .buttonStyle(GlassButton())
            if let note { Text(note).font(Ink.mono(11)).foregroundStyle(Ink.dim) }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
    }

    private func say(_ s: String) { note = s; Memory.note = s }

    private func sample(_ name: String, _ s: Scheme) -> some View {
        let on = setting.word == nil && (slot == .light ? setting.light : slot == .dark ? setting.dark : setting.dark == setting.light ? setting.dark : "") == name
        return Button { choose(name) } label: {
            HStack(spacing: 6) {
                Text("❯").foregroundStyle(hue(s.ansi[2]))
                Text(name).foregroundStyle(hue(s.foreground)).lineLimit(1)
                Spacer()
                ForEach(1..<7, id: \.self) { i in Circle().fill(hue(s.ansi[i])).frame(width: 9, height: 9) }
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(hue(s.background), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(on ? Ink.accent : Ink.text.opacity(0.08), lineWidth: on ? 2 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).id(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func hue(_ v: Int) -> Color { Color(nsColor: Ink.make(v)) }

    private func choose(_ name: String) {
        var s = setting.word == nil ? setting : ThemeSetting(dark: "", light: "")
        switch slot {
        case .always: s = ThemeSetting(dark: name, light: name)
        case .dark: s.dark = name
        case .light: s.light = name
        }
        var look = prefs.look
        look.theme = s.text
        // At the usual glass strength a theme's own background hardly shows, and light ones are hard to read over a dark window.
        if setting.word != nil, look.opacity < 0.8 { look.opacity = 0.8 }
        prefs.look = look
    }

    private func download() {
        loading = true
        Task {
            do { say("Added \(try await Themes.download()) themes.") } catch { say("Could not get the themes: \(error.localizedDescription)") }
            all = Themes.all()
            loading = false
        }
    }
}

/// Which developer apps Enma works with, and what each one adds.
struct AppsPage: View {
    @State private var access = Ghostty.Access.notAsked
    @State private var running = true

    var body: some View {
        Text("These work without setup when the app is on this Mac.").foregroundStyle(Ink.dim).padding(.bottom, 6)
        if Ghostty.isInstalled {
            item("com.mitchellh.ghostty", "Ghostty", access == .allowed ? "Knows your folder, and when Claude Code or Codex is running." : access == .denied ? "Turned off in System Settings, Privacy, Automation." : running ? "Allow access to see your folder and the agent running in it." : "Open Ghostty first, then allow access.") {
                switch access {
                case .allowed: tick
                case .denied: Button("open settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }.buttonStyle(GlassButton())
                case .notAsked: Button("allow access") { Task { access = await Task.detached { Ghostty.access(ask: true) }.value } }.buttonStyle(GlassButton(prominent: true)).disabled(!running)
                }
            }
            .task {
                running = !NSRunningApplication.runningApplications(withBundleIdentifier: Themes.ghosttyID).isEmpty
                access = await Task.detached { Ghostty.access() }.value
            }
        }
        ForEach(Agent.allCases.filter(\.isInstalled), id: \.self) { a in
            item(nil, a.name, a == .claude ? "Press tab to paste files as @mentions, code as blocks and pictures as files. Press a to send an item." : "Press tab to paste code as blocks and pictures as files. Press a to send an item.") { tick }
        }
        if let e = Editor.installed {
            item(Bundle(url: e.app)?.bundleIdentifier, e.name, "Remembers the language of copied code. Press x to open, compare two items, or go to a line in an error.") { tick }
        }
        if Vim.isInstalled {
            item(nil, "Neovim", "In Ghostty, remembers the file, line and language you copied from. Press x to go to a line in an error. ") { tick }
        }
        ForEach([("com.t3tools.t3code", "T3 Code"), ("com.anthropic.claudefordesktop", "Claude"), ("com.openai.codex", "Codex app"), ("com.openai.chat", "ChatGPT")], id: \.0) { id, name in
            if installed(id) { item(id, name, "Press tab to paste code as a block with its language.") { tick } }
        }
        if let b = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) {
            item(Bundle(url: b)?.bundleIdentifier, (FileManager.default.displayName(atPath: b.path) as NSString).deletingPathExtension,
                 "Press w to open every link in an item\(LinkOpener.hasGroups ? ", or x to open them as a tab group" : ""). Remembers the page a copy came from, if the browser says.") { tick }
        }
        item(nil, "GitHub links", "Press x for owner/repo#12, a clone command, or a command to check out the pull request.") { tick }
    }

    private var tick: some View { Image(systemName: "checkmark").foregroundStyle(Ink.green).accessibilityLabel("On") }
    private func installed(_ id: String) -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil }

    private func item(_ id: String?, _ title: String, _ detail: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            if let icon = AppIcons.icon(id) { Image(nsImage: icon).resizable().frame(width: 24, height: 24) } else { Image(systemName: "terminal").frame(width: 24).foregroundStyle(Ink.accent) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(Ink.mono(11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
    }
}

/// One line in Settings: a title, a note under it, and a control.
struct SettingRow<Control: View>: View {
    let title: String, detail: String?
    @ViewBuilder let control: Control
    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) { self.title = title; self.detail = detail; self.control = control() }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let detail { Text(detail).font(Ink.mono(11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Ink.text.opacity(0.08).frame(height: 1) }
    }
}

struct RemoveButton: View {
    let name: String, action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Ink.dim).accessibilityLabel("Remove \(name)")
    }
}

/// Shortcuts are added one at a time, and only when they take an item and give something back.
struct ShortcutsPage: View {
    @ObservedObject var prefs: Preferences
    @State private var available: [String] = []
    @State private var picked: String?
    @State private var busy: String?
    @State private var note: String?
    @State private var failed = false

    var body: some View {
        SettingRow("Your shortcuts", "Each takes the selected item, and what it gives back is pasted. They show under X.") {
            Menu("pick one…") {
                let used = Set(prefs.shortcuts + prefs.pictureShortcuts)
                ForEach(available.filter { !used.contains($0) }, id: \.self) { n in Button(n) { choose(n) } }
                if available.isEmpty { Text("No shortcuts on this Mac") }
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(busy != nil)
        }
        .task { available = await Shortcuts.list() }
        SettingRow("Make a new one", "Opens a starter in Shortcuts that already takes the item and gives it back. Add your steps, then pick it here.") {
            Button("make one", action: make).buttonStyle(GlassButton(prominent: true)).disabled(busy != nil)
        }
        if let busy { Text(busy).foregroundStyle(Ink.dim).padding(.top, 10) }
        if let picked, busy == nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("\"\(picked)\" takes input. To see if it gives something back, Enma runs it once with a sample. It really runs, so anything it sends or changes will happen.").fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("try with text") { test(picked, picture: false) }.buttonStyle(GlassButton(prominent: true))
                    Button("try with a picture") { test(picked, picture: true) }.buttonStyle(GlassButton())
                    Button("cancel") { self.picked = nil }.buttonStyle(GlassButton())
                }
            }
            .padding(.vertical, 10)
        }
        if let note { Text(note).foregroundStyle(failed ? Ink.orange : Ink.green).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.vertical, 10) }
        ForEach(prefs.shortcuts, id: \.self) { n in line(n, "text") { prefs.shortcuts.removeAll { $0 == n } } }
        ForEach(prefs.pictureShortcuts, id: \.self) { n in line(n, "pictures") { prefs.pictureShortcuts.removeAll { $0 == n } } }
    }

    private func line(_ name: String, _ kind: String, _ remove: @escaping () -> Void) -> some View {
        HStack {
            Text(name).lineLimit(1)
            Text(!available.isEmpty && !available.contains(name) ? "not found in Shortcuts" : "for \(kind)").foregroundStyle(Ink.dim)
            Spacer()
            RemoveButton(name: name, action: remove)
        }
        .frame(height: 30)
    }
    private func say(_ s: String, failed: Bool) { note = s; self.failed = failed }

    private func choose(_ name: String) {
        picked = nil; note = nil; busy = "Checking \(name)…"
        Task {
            do { try await Shortcuts.checkInput(name); picked = name } catch { say(error.localizedDescription, failed: true) }
            busy = nil
        }
    }
    private func test(_ name: String, picture: Bool) {
        note = nil; busy = "Running \(name)…"
        Task {
            do {
                let r = try await Shortcuts.test(name, picture: picture)
                if picture { prefs.pictureShortcuts.append(name) } else { prefs.shortcuts.append(name) }
                say("Added. It gave back " + (r.string.map { "\"\($0.prefix(80))\"" } ?? "a picture") + ".", failed: false)
                picked = nil
            } catch { say(error.localizedDescription, failed: true) }
            busy = nil
        }
    }
    private func make() {
        note = nil; busy = "Preparing the starter…"
        Task {
            if await Shortcuts.makeStarter() { say("Add it in Shortcuts, put in your steps, then pick it here.", failed: false) } else {
                Shortcuts.openEmpty()
                say("The starter could not be prepared, so an empty shortcut was opened. Turn on receiving input, and end with Stop and Output.", failed: true)
            }
            busy = nil
            // The new one appears in the list once the user has added it.
            for _ in 0..<60 { try? await Task.sleep(for: .seconds(2)); available = await Shortcuts.list(); if Task.isCancelled { return } }
        }
    }
}

/// The user's own commands, and the programs that ready-made ones need.
struct CommandsPage: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var tools = CommandTools.shared

    var body: some View {
        SettingRow("Ready-made commands", "Press | on an item to see them. \(Recipe.all.filter(tools.has).count) of \(Recipe.all.count) work on this Mac now.") { EmptyView() }
            .task { await tools.refresh() }
        if tools.brew == nil {
            SettingRow("Homebrew", "Some commands need extra programs, and Enma installs those only with Homebrew. It is not on this Mac, so they are hidden.") {
                Button("get homebrew") { NSWorkspace.shared.open(URL(string: "https://brew.sh")!) }.buttonStyle(GlassButton())
            }
        } else if !tools.missing.isEmpty {
            SettingRow("Get more", "Installed with Homebrew, together with whatever each one needs.") {
                if tools.isBusy { Button("stop") { tools.stop() }.buttonStyle(GlassButton()) }
                else { Button("install all \(tools.missing.count)") { tools.install(tools.missing) }.buttonStyle(GlassButton(prominent: true)) }
            }
            ForEach(CommandTools.all.filter { tools.missing.contains($0.brew) }, id: \.brew) { t in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.brew)
                        Text(detail(t.brew) ?? t.titles.joined(separator: ", ")).font(Ink.mono(11)).foregroundStyle(isFailed(t.brew) ? Ink.orange : Ink.dim).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    switch tools.states[t.brew] {
                    case .installing: ProgressView().controlSize(.small)
                    case .waiting: Text("waiting").foregroundStyle(Ink.dim)
                    default: Button("install") { tools.install([t.brew]) }.buttonStyle(GlassButton())
                    }
                }
                .padding(.vertical, 7)
            }
        }
        SettingRow("Your commands", "In the | window, ⌘S keeps a command here and in the X list.") { EmptyView() }
        ForEach(prefs.pipes, id: \.self) { c in
            HStack { Text(c).foregroundStyle(Ink.dim).lineLimit(1); Spacer(); RemoveButton(name: c) { prefs.pipes.removeAll { $0 == c } } }.padding(.leading, 12).frame(height: 28)
        }
    }
    private func isFailed(_ n: String) -> Bool { if case .failed? = tools.states[n] { true } else { false } }
    private func detail(_ n: String) -> String? {
        switch tools.states[n] { case .installing(let l): l; case .failed(let l): l; default: nil }
    }
}
