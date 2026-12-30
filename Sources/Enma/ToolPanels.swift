import AppKit
import EnmaCore
import SwiftUI

/// Runs one shell command with text as its input. Only ever started by the user pressing return or choosing a saved command.
final class ShellCommand: @unchecked Sendable {
    struct Result: Sendable { var output = Data(), errors = Data(), status: Int32 = 0, timedOut = false, cut = false
        /// Without the final return most tools add. Nil when it is not text.
        var text: String? { String(data: output, encoding: .utf8).map { $0.hasSuffix("\n") ? String($0.dropLast()) : $0 } }
        var problem: String? {
            if timedOut { return "Stopped, it took too long." }
            if cut { return "Stopped, it printed too much." }
            let e = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return !e.isEmpty ? String(e.suffix(2000)) : status != 0 ? "It ended with code \(status)." : text == nil ? "It printed something that is not text." : nil
        }
    }
    private static let most = 2_000_000
    private let p = Process(), lock = NSLock()
    private var result = Result(), done: CheckedContinuation<Result, Never>?

    /// Paths arrive as "$@", so nothing in a file name can be read as part of the command.
    func run(_ command: String, input: String, paths: [String] = [], in folder: String?, timeout: TimeInterval = 20) async -> Result {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { ["zsh", "bash"].contains(($0 as NSString).lastPathComponent) && FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let out = Pipe(), err = Pipe(), feed = Pipe()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-c", command, "enma"] + paths
        p.currentDirectoryURL = URL(fileURLWithPath: folder.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? NSHomeDirectory())
        p.standardOutput = out; p.standardError = err; p.standardInput = feed
        // Homebrew's folder, for people whose shell settings do not add it.
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin"]) { $1 }
        // A command that ignores its input must not take Enma down with it.
        _ = fcntl(feed.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return await withCheckedContinuation { c in
            done = c
            let ends = DispatchGroup()
            func collect(_ pipe: Pipe, _ to: WritableKeyPath<Result, Data>) {
                ends.enter()
                pipe.fileHandleForReading.readabilityHandler = { [self] h in
                    let d = h.availableData
                    guard !d.isEmpty else { h.readabilityHandler = nil; ends.leave(); return }
                    lock.lock()
                    if result[keyPath: to].count + d.count <= Self.most { result[keyPath: to].append(d) } else { result.cut = true }
                    let stop = result.cut
                    lock.unlock()
                    if stop { self.stop() }
                }
            }
            collect(out, \.output); collect(err, \.errors)
            ends.enter()
            p.terminationHandler = { _ in ends.leave() }
            do { try p.run() } catch {
                out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil
                p.terminationHandler = nil
                result.errors = Data(error.localizedDescription.utf8)
                finish()
                return
            }
            let writer = feed.fileHandleForWriting
            DispatchQueue.global().async { try? writer.write(contentsOf: Data(input.utf8)); try? writer.close() }
            ends.notify(queue: .global()) { [self] in lock.lock(); result.status = p.terminationStatus; lock.unlock(); finish() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
                lock.lock(); let waiting = done != nil; if waiting { result.timedOut = true }; lock.unlock()
                guard waiting else { return }
                stop()
                // Something it left behind may still hold the output open.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.finish() }
            }
        }
    }
    private func finish() {
        lock.lock(); let c = done, r = result; done = nil; lock.unlock()
        c?.resume(returning: r)
    }
    /// Ends every program in the command, not only the shell.
    func stop() {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        if getpgid(pid) == pid { killpg(pid, SIGTERM) } else { p.terminate() }
    }
}

/// A small window that takes the keyboard and leaves the app behind in front, ready for the paste.
final class ToolPanel: NSPanel {
    /// Returns true when the key was used.
    var key: (_ character: String, _ code: UInt16, _ command: Bool) -> Bool = { _, _, _ in false }
    var vim = false
    /// Commands are written in Latin letters, whichever keyboard was in use before.
    var latin = false
    var closed: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func makeFirstResponder(_ r: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(r)
        if latin, let input = (firstResponder as? NSTextView)?.inputContext, input.allowedInputSourceLocales == nil {
            input.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
        }
        return ok
    }
    override func close() {
        super.close()
        closed()
        closed = {}; key = { _, _, _ in false }
        contentView = nil
    }

    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, !e.modifierFlags.contains(.command) {
            if e.keyCode == 53 { close(); return }
            // Control with J and K moves for Vim users, because the letters alone are typed.
            if vim, e.modifierFlags.contains(.control), let arrow: UInt16 = [38: 125, 40: 126][e.keyCode] { _ = key("", arrow, false); return }
            // Return and the arrows also choose words in Japanese and Chinese input.
            let composing = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
            if !composing, key(e.charactersIgnoringModifiers ?? "", e.keyCode, false) { return }
        }
        super.sendEvent(e)
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command), let c = e.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: e) }
        if c == "w" { close(); return true }
        if key(c, e.keyCode, true) { return true }
        let undo = e.modifierFlags.contains(.shift) ? "redo:" : "undo:"
        guard let action = ["c": "copy:", "x": "cut:", "v": "paste:", "a": "selectAll:", "z": undo][c] else { return super.performKeyEquivalent(with: e) }
        return firstResponder?.tryToPerform(Selector(action), with: nil) ?? false
    }
}

/// The windows behind the "|", E, T and A keys. One at a time.
@MainActor final class ToolPanels {
    private let store: HistoryStore, paster: Paster, prefs: Preferences
    var say: (String) -> Void = { _ in }
    private var panel: ToolPanel?

    init(store: HistoryStore, paster: Paster, prefs: Preferences) { self.store = store; self.paster = paster; self.prefs = prefs }

    /// What to say when the tool cannot be used on these items, or nil.
    static func refusal(_ tool: RingTool, _ items: [ClipItem], _ text: (ClipItem) -> String) -> String? {
        if tool == .trail { return nil }
        if items.contains(where: \.sensitive) { return "not for hidden items" }
        // One copied picture can be handed to a command as a file.
        if tool == .pipe, items.count == 1 { return nil }
        if items.isEmpty || items.contains(where: { [.image, .pdf].contains($0.kind) }) { return "only for text" }
        guard tool == .example else { return nil }
        let n = ExampleModel.lines(items.map(text)).count
        return n < 2 ? (KeyList.marking ? "mark two items, or pick text with lines" : "pick text with two lines or more") : n > ExampleModel.most ? "too many lines, \(ExampleModel.most) at most" : nil
    }

    func pipe(_ items: [ClipItem]) {
        var paths = items.allSatisfy { $0.kind == .file } ? items.flatMap(\.filePaths) : []
        if let i = items.first, [.image, .pdf].contains(i.kind) {
            let png = i.kind == .image
            guard let d = store.payload(for: i.id)?.first(png ? PasteType.png : PasteType.pdf), let u = TempFiles.write(d, png ? "copied.png" : "copied.pdf") else { NSSound.beep(); return }
            paths = [u.path]
        }
        let m = PipeModel(input: paths.isEmpty ? items.map(paster.text).joined(separator: "\n") : paths.joined(separator: "\n"), language: items.count == 1 ? items[0].language : nil, paths: paths, folder: paster.context.folders.first, saved: prefs.pipes)
        m.say = say
        Task { await CommandTools.shared.refresh(); m.toolsFound() }
        show(PipeView(model: m), CGSize(width: 600, height: 360), latin: true) { [weak self, prefs] c, code, command in
            if [36, 76].contains(code) {
                if m.isReady, let out = m.output { self?.paste(out) } else { m.enter() }
                return true
            }
            if command, c == "s" { m.save(prefs); return true }
            if [125, 126].contains(code), !command { return m.move(code == 125 ? 1 : -1) }
            return false
        } closed: { m.stop() }
    }

    func example(_ items: [ClipItem]) {
        let m = ExampleModel(items.map(paster.text))
        show(ExampleView(model: m), CGSize(width: 680, height: 400)) { [weak self] _, code, command in
            guard command, [36, 76].contains(code) else { return false }
            self?.paste(m.output)
            return true
        }
    }

    func trail() {
        let m = TrailModel(Array(store.items.prefix(500)))
        let vim = prefs.vimKeys, back = prefs.shiftGoesBack
        show(TrailView(model: m), CGSize(width: 620, height: 460)) { [weak self] c, code, command in
            if !command, c.lowercased() == "t" { m.move(back && c == "T" ? -1 : 1); return true }
            if !command, vim, ["j", "k"].contains(c) { m.move(c == "j" ? 1 : -1); return true }
            switch code {
            case 125 where !command: m.move(1)
            case 126 where !command: m.move(-1)
            case 36, 76: self?.paste(m.markdown)
            default:
                if command, c == "c" {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(m.markdown, forType: .string)
                    self?.close(); self?.say("copied as Markdown")
                } else if !command, c == "a" { self?.summarise(m) } else { return command ? false : true }
            }
            return true
        }
    }
    private func summarise(_ m: TrailModel) {
        guard Assistant.unavailable == nil, !m.markdown.isEmpty else { say(Assistant.unavailable ?? "nothing to read"); return }
        answer(Assistant.Job(title: "What I worked on", symbol: "sparkles", instruction: "This is a list of things the user copied, with times and places. Say in at most five short bullet points what they were working on."), .text(m.markdown))
    }

    /// Shows the answer first. Return pastes it into the app that was in front.
    func answer(_ job: Assistant.Job, _ input: Assistant.Input) {
        let long = if case .text(let s) = input { s.count > Assistant.textLimit } else { false }
        let m = AssistantAnswer(title: job.title, shortened: long)
        show(AssistantView(answer: m), CGSize(width: 560, height: 320)) { [weak self] c, code, command in
            if [36, 76].contains(code) { if m.isReady { self?.paste(m.text) }; return true }
            guard command, c == "c", m.isReady else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(m.text, forType: .string)
            self?.close(); self?.say("copied")
            return true
        } closed: { m.stop() }
        m.start(job, input)
    }

    func close() { panel?.close(); panel = nil }

    private func paste(_ s: String) {
        guard !s.isEmpty else { NSSound.beep(); return }
        close()
        // The app behind needs a moment to get the keyboard back. What was on screen is what is pasted.
        Task { try? await Task.sleep(for: .milliseconds(120)); paster.deliver([ClipReader.text(s)]) }
    }

    private func show(_ view: some View, _ size: CGSize, latin: Bool = false, key: @escaping (String, UInt16, Bool) -> Bool, closed: @escaping @MainActor () -> Void = {}) {
        close()
        guard let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        let k = Look.now.scale, w = min(size.width * k, area.width - 40), h = min(size.height * k, area.height - 40)
        let p = ToolPanel(contentRect: NSRect(x: area.midX - w / 2, y: area.midY - h / 2 + area.height * 0.06, width: w, height: h), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = Capture.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.sharingType = Capture.sharing
        p.minSize = NSSize(width: 420, height: 240)
        p.appearance = Look.now.appearance
        p.key = key
        p.vim = prefs.vimKeys
        p.latin = latin
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        p.closed = closed
        panel = p
        p.makeKeyAndOrderFront(nil)
    }
}

/// The frame shared by the three windows: a prompt line, the content, and the keys.
struct ToolFrame<Head: View, Content: View>: View {
    let hints: [(String, String)]
    @ViewBuilder let head: Head
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) { Text("❯").foregroundStyle(Ink.accent); head }.lineLimit(1).padding(.horizontal, 18).frame(height: 40)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 12) { ForEach(hints, id: \.0) { KeyHint($0.0, $0.1) }; Spacer(minLength: 0) }
                .font(Ink.mono(11)).lineLimit(1).padding(.horizontal, 18).frame(height: 38)
        }
        .font(Ink.mono(12)).foregroundStyle(Ink.text).tint(Ink.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(GlassGround())
    }
}

// MARK: Command

@MainActor final class PipeModel: ObservableObject {
    struct Choice: Identifiable, Equatable { let title: String, command: String, note: String, missing: String?; var id: String { command } }
    @Published var command = "" { didSet { if command != oldValue, !choosing { offer = nil; index = command.isEmpty ? 0 : nil } } }
    /// The highlighted ready-made command. Nil while the user writes one, so return runs what they wrote.
    @Published var index: Int? = 0
    @Published var output: String?
    @Published var problem: String?
    @Published var running = false
    @Published var kept = false
    /// A program the chosen command needs. Return installs it.
    @Published var offer: String?
    @Published private var installed: Set<String>
    let input: String, paths: [String], folder: String?
    private let saved: [String], needs: Set<Recipe.Need>
    private var ran: String?, current: ShellCommand?, choosing = false
    let tools: CommandTools
    var say: (String) -> Void = { _ in }

    init(input: String, language: String? = nil, paths: [String] = [], folder: String?, saved: [String] = [], tools: CommandTools? = nil) {
        let tools = tools ?? .shared
        self.tools = tools; installed = tools.installed
        self.input = input; self.paths = paths; self.folder = folder; self.saved = saved
        needs = Recipe.needs(of: input, language: language, paths: paths)
    }

    /// The output on screen belongs to the command as it is written now.
    var isReady: Bool { !running && ran == command && output?.isEmpty == false }
    var showsResult: Bool { running || offer != nil || (ran != nil && ran == command) }
    var choices: [Choice] {
        let all = saved.map { Choice(title: "Kept", command: $0, note: "", missing: nil) } + Recipe.suited(to: needs, installed: installed).filter { !saved.contains($0.command) }.compactMap { r -> Choice? in
            let missing = tools.looked && r.brew != nil && !installed.contains(r.tool) ? r.brew : nil
            // Without Homebrew there is no way to offer it, so it is not shown at all.
            if missing != nil, tools.brew == nil { return nil }
            return Choice(title: r.title, command: r.command, note: missing != nil ? "not installed" : r.network ? "uses the internet" : "", missing: missing)
        }
        let words = command.lowercased().split(separator: " ")
        return words.isEmpty ? all : all.filter { c in words.allSatisfy { "\(c.title) \(c.command)".lowercased().contains($0) } }
    }

    /// A list that changes under a finger could run the wrong thing, so not once the user has moved in it.
    func toolsFound() { if index == nil || index == 0 { installed = tools.installed } }

    func move(_ by: Int) -> Bool {
        let n = showsResult ? 0 : choices.count
        guard n > 0 else { return false }
        index = index.map { ($0 + by + n) % n } ?? (by > 0 ? 0 : n - 1)
        return true
    }
    func enter() {
        if let name = offer { install(name) } else if !showsResult, let i = index, choices.indices.contains(i) { choose(choices[i]) } else { run() }
    }
    func choose(_ c: Choice) {
        choosing = true; command = c.command; choosing = false
        output = nil; problem = nil
        if let m = c.missing { offer = m } else { run() }
    }
    /// Carries on if the window is closed, and says so when it is done.
    private func install(_ name: String) {
        if case .installing? = tools.states[name] { return }
        if tools.states[name] == .waiting { return }
        let wanted = command
        tools.install([name]) { [weak self, say] ok in
            say(ok ? "\(name) is installed" : "\(name) was not installed")
            guard let self, ok, self.offer == name, self.command == wanted, !self.closed else { return }
            self.installed = self.tools.installed
            self.offer = nil
            self.run()
        }
    }
    private var closed = false

    func run() {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !running else { return }
        running = true; kept = false; output = nil; problem = nil
        let was = command, shell = ShellCommand()
        current = shell
        Task {
            let r = await shell.run(c, input: input, paths: paths, in: folder)
            running = false; ran = was
            output = r.text; problem = r.problem
            // A command the user wrote or kept may need something that can be installed too.
            if r.status == 127, tools.brew != nil, let m = Recipe.all.first(where: { r in r.brew != nil && !tools.has(r) && c.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.contains(Substring(r.tool)) }) { offer = m.brew; output = nil; problem = nil }
        }
    }
    func stop() { closed = true; current?.stop() }

    func save(_ prefs: Preferences) {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !c.contains(where: \.isNewline) else { return }
        if !prefs.pipes.contains(c) { prefs.pipes.append(c) }
        kept = true
    }
}

struct PipeView: View {
    @ObservedObject var model: PipeModel
    @ObservedObject private var tools: CommandTools
    init(model: PipeModel) { self.model = model; tools = model.tools }
    @FocusState private var typing: Bool

    var body: some View {
        ToolFrame(hints: [model.offer != nil ? ("↩", "install") : model.isReady ? ("↩", "paste this") : ("↩", "run")] + (model.command.isEmpty ? [] : [("⌘S", model.kept ? "kept" : "keep")]) + (model.showsResult ? [] : [("↑↓", "choose")]) + [("esc", "close")]) {
            Text("|").foregroundStyle(Ink.accent)
            TextField("command", text: $model.command, prompt: Text("")).textFieldStyle(.plain).focused($typing)
                .background(alignment: .leading) { if model.command.isEmpty { Text("pick one, or write a command").foregroundStyle(Ink.dim).allowsHitTesting(false).accessibilityHidden(true) } }
            if model.running { Text("running…").foregroundStyle(Ink.dim) }
        } content: {
            if model.showsResult { result } else { choices }
        }
        .onAppear { DispatchQueue.main.async { typing = true } }
    }

    private var choices: some View {
        let all = model.choices
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if all.isEmpty { Text("Press return to run what you wrote.").foregroundStyle(Ink.dim).padding(10).frame(maxWidth: .infinity, alignment: .leading) }
                    ForEach(Array(all.enumerated()), id: \.offset) { i, c in
                        HStack(spacing: 12) {
                            Text(c.title).foregroundStyle(c.missing != nil ? Ink.dim : Ink.text).frame(width: 190 * Look.now.scale, alignment: .leading)
                            Text(c.command).foregroundStyle(Ink.dim).truncationMode(.tail)
                            Spacer(minLength: 0)
                            Text(c.note).font(Ink.mono(10)).foregroundStyle(c.missing != nil ? Ink.dim : Ink.orange).layoutPriority(1)
                        }
                        .lineLimit(1).padding(.horizontal, 10).frame(height: RingView.rowHeight)
                        .background(i == model.index ? Ink.accent.opacity(0.36) : .clear, in: RingView.highlight)
                        .contentShape(Rectangle()).onTapGesture { model.choose(c) }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(i == model.index ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, 8)
            }
            .onChange(of: model.index) { _, i in if let i { proxy.scrollTo(i) } }
        }
    }

    private var result: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let name = model.offer {
                    switch tools.states[name] {
                    case .installing(let line): Text("Installing \(name)…"); Text(line).foregroundStyle(Ink.dim).lineLimit(2); Text("You can close this. It carries on.").foregroundStyle(Ink.dim)
                    case .waiting: Text("\(name) is next. Another install is running.")
                    case .failed(let why): Text("\(name) was not installed.").foregroundStyle(Ink.orange); Text(why).foregroundStyle(Ink.dim).textSelection(.enabled); Text("Press return to try again.")
                    case nil: Text("\(name) is not on this Mac. Do you want to install it?"); Text("Press return to install it with Homebrew, then your command runs. Press esc for no.").foregroundStyle(Ink.dim)
                    }
                }
                if let p = model.problem { Text(p).foregroundStyle(model.output == nil ? Ink.orange : Ink.red).textSelection(.enabled) }
                if let out = model.output {
                    if out.isEmpty { if model.problem == nil { Text("It printed nothing.").foregroundStyle(Ink.dim) } } else { Text(out.prefix(20_000)).textSelection(.enabled) }
                }
            }
            .lineSpacing(3).frame(maxWidth: .infinity, alignment: .topLeading).padding(.horizontal, 18).padding(.vertical, 6)
        }
    }
}

// MARK: Example

@MainActor final class ExampleModel: ObservableObject {
    static let most = 500
    let originals: [String]
    @Published var results: [String]
    /// Rows the user wrote. The rest follow from them.
    @Published var written = Set<Int>()
    /// Rows the rule does not reach. They keep their text.
    @Published var missed = Set<Int>()
    @Published var problem: String?
    private var work: Task<Void, Never>?

    /// Marked items each make a row. One item is split into its lines.
    nonisolated static func lines(_ texts: [String]) -> [String] {
        texts.count == 1 ? texts[0].components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } : texts.map { $0.trimmingCharacters(in: .newlines) }
    }
    init(_ texts: [String]) { originals = Self.lines(texts); results = originals }
    var output: String { results.joined(separator: "\n") }

    func write(_ i: Int, _ s: String) {
        guard results[i] != s else { return }
        results[i] = s
        written.insert(i)
        work?.cancel()
        let originals = originals, examples = written.sorted().map { (from: originals[$0], to: results[$0]) }
        work = Task {
            // Waits for a pause in typing.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { Example.learn(examples).map { e in originals.map(e.apply) } }.value
            guard !Task.isCancelled else { return }
            problem = found == nil ? "no single rule fits these examples" : nil
            var missed = Set<Int>()
            for i in originals.indices where !written.contains(i) {
                if let r = found?[i] { results[i] = r } else { results[i] = originals[i]; if found != nil { missed.insert(i) } }
            }
            self.missed = missed
        }
    }
}

struct ExampleView: View {
    @ObservedObject var model: ExampleModel
    @FocusState private var row: Int?

    var body: some View {
        ToolFrame(hints: [("tab", "next row"), ("⌘↩", "paste all"), ("esc", "close")]) {
            Text("teach by example")
            Spacer()
            if let p = model.problem { Text(p).foregroundStyle(Ink.orange) }
            else if !model.missed.isEmpty { Text("\(model.missed.count) unchanged").foregroundStyle(Ink.orange) }
            else { Text(model.written.isEmpty ? "edit one row, the others follow" : "fix any row that is wrong").foregroundStyle(Ink.dim) }
        } content: {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.originals.indices, id: \.self) { i in
                        HStack(spacing: 10) {
                            Text(model.originals[i].replacingOccurrences(of: "\n", with: " ⏎ ")).foregroundStyle(Ink.dim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Ink.dim)
                            TextField("result \(i + 1)", text: Binding(get: { model.results[i] }, set: { model.write(i, $0) }), prompt: Text("")).textFieldStyle(.plain).focused($row, equals: i)
                                .foregroundStyle(model.written.contains(i) ? Ink.accent : model.missed.contains(i) ? Ink.orange : Ink.text)
                                .onSubmit { row = min(i + 1, model.originals.count - 1) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10).frame(height: RingView.rowHeight)
                        .background(row == i ? Ink.accent.opacity(0.2) : .clear, in: RingView.highlight)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .onAppear { DispatchQueue.main.async { row = 0 } }
    }
}

// MARK: Trail

@MainActor final class TrailModel: ObservableObject {
    let parts: [[ClipItem]]
    @Published var index = 0
    init(_ items: [ClipItem]) { parts = Trail.stretches(items) }
    var markdown: String { parts.indices.contains(index) ? Trail.markdown(parts[index]) : "" }
    func move(_ by: Int) { index = max(0, min(index + by, parts.count - 1)) }
}

struct TrailView: View {
    @ObservedObject var model: TrailModel

    var body: some View {
        ToolFrame(hints: [("↑↓", "choose"), ("↩", "paste as a list"), ("⌘C", "copy"), ("a", "summarise"), ("esc", "close")]) {
            Text("work trail")
            Spacer()
            Text("split where you paused").foregroundStyle(Ink.dim)
        } content: {
            if model.parts.isEmpty { Text("Nothing copied yet").foregroundStyle(Ink.dim).padding(.horizontal, 18) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(model.parts.enumerated()), id: \.offset) { n, part in
                            stretch(part, n == model.index).id(n).onTapGesture { model.index = n }
                                .accessibilityElement(children: .combine).accessibilityAddTraits(n == model.index ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .onChange(of: model.index) { _, i in proxy.scrollTo(i) }
            }
        }
    }

    private func stretch(_ part: [ClipItem], _ on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(part[0].createdAt.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(on ? Ink.accent : Ink.soft)
                Text("\(clock(part[0])) to \(clock(part[part.count - 1]))").foregroundStyle(Ink.dim)
                Spacer()
                Text("\(part.count) \(part.count == 1 ? "copy" : "copies")").foregroundStyle(Ink.dim)
            }
            .frame(height: 28)
            ForEach(part) { i in
                HStack(spacing: 10) {
                    Text(clock(i)).foregroundStyle(Ink.dim).frame(width: 62 * Look.now.scale, alignment: .trailing)
                    Image(systemName: i.kind.symbol).font(.system(size: 10)).foregroundStyle(i.kind.tint).frame(width: 16)
                    Text(Secrets.hidden(i.title).replacingOccurrences(of: "\n", with: " ")).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let p = Trail.place(i) { Text(p.lowercased()).foregroundStyle(Ink.dim).layoutPriority(1) }
                }
                .lineLimit(1).frame(height: 24)
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 6)
        .background(on ? Ink.accent.opacity(0.16) : .clear, in: RingView.highlight)
        .contentShape(Rectangle())
    }
    private func clock(_ i: ClipItem) -> String { i.createdAt.formatted(date: .omitted, time: .shortened) }
}
