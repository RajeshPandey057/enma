import AppKit
import Combine
import EnmaCore
import SwiftUI

/// One plain Markdown file that is always a key press away.
@MainActor final class Scratchpad: ObservableObject {
    @Published var text = ""
    @Published var problem: String?
    /// The result waiting for Tab, when the current line ends with "=".
    @Published var answer: String?
    /// Nil when Vim is off.
    @Published var vim: PadTextView.VimState?
    private let prefs: Preferences
    private let paster: Paster
    private let standard: URL
    private var panel: PadPanel?
    private(set) var editor: PadTextView?
    private var stamp: Date?
    private var unsaved = false
    private var saveTimer: Timer?
    private var watch: Timer?
    private var toast: NSPanel?
    private var following: AnyCancellable?

    init(prefs: Preferences, paster: Paster, folder: URL) {
        self.prefs = prefs; self.paster = paster
        standard = folder.appendingPathComponent("Scratchpad.md")
        // Read when it is first needed. macOS asks before an app may use Documents, and that must not greet a new user.
        following = prefs.$scratchpadVim.sink { [weak self] on in MainActor.assumeIsolated { self?.editor?.useVim(on) } }
    }

    var url: URL {
        let chosen = prefs.scratchpadFile
        return (chosen.isEmpty ? standard : URL(fileURLWithPath: (chosen as NSString).expandingTildeInPath)).resolvingSymlinksInPath()
    }
    var isFocused: Bool { panel?.isKeyWindow == true }
    var isShown: Bool { panel?.isVisible == true }

    // MARK: File

    private func modified(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }

    /// Another app, or another Mac through a synced folder, may change the file too.
    func load() {
        guard !unsaved else { return }
        let now = modified(url)
        guard now != stamp || loadedFrom != url else { return }
        loadedFrom = url
        stamp = now
        guard now != nil else { set(""); return }
        guard let s = try? String(contentsOf: url, encoding: .utf8) else {
            // Forgetting the date makes the next save keep a copy of whatever this is.
            stamp = nil; set("")
            problem = "The file cannot be read as text."
            return
        }
        problem = nil
        set(s)
    }
    private var loadedFrom: URL?

    private func set(_ s: String) {
        guard s != text else { return }
        text = s
        editor?.show(s)
    }

    func edited(_ s: String) {
        guard s != text else { return }
        text = s
        unsaved = true
        saveTimer?.invalidate()
        saveTimer = .scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.save() } }
    }

    func save() {
        saveTimer?.invalidate()
        guard unsaved else { return }
        // The page goes back to the file it came from, even if another was chosen since.
        let to = loadedFrom ?? url, fm = FileManager.default
        do {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Both versions are kept when the file changed underneath.
            if let now = modified(to), now != stamp, (try? String(contentsOf: to, encoding: .utf8)) != text {
                try fm.copyItem(at: to, to: sibling("\(to.deletingPathExtension().lastPathComponent) (other copy \(Self.time()) \(UUID().uuidString.prefix(4))).md"))
            }
            try text.write(to: to, atomically: true, encoding: .utf8)
            stamp = modified(to)
            unsaved = false
            problem = nil
        } catch { problem = "Not saved: \(error.localizedDescription)" }
    }

    private func sibling(_ name: String) -> URL { (loadedFrom ?? url).deletingLastPathComponent().appendingPathComponent(name) }
    private static func time() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: Date())
    }

    /// Files the page under its date and starts a new one.
    func archive() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        let folder = sibling("Scratchpad Archive")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: folder.appendingPathComponent("\(Self.time()) \(UUID().uuidString.prefix(4)).md"), atomically: true, encoding: .utf8)
        } catch { problem = "Not archived: \(error.localizedDescription)"; return }
        editor?.replaceAll("")
        say("archived")
    }

    // MARK: Adding items

    func add(_ items: [ClipItem], store: HistoryStore) {
        // The pad is a plain file, and may be in a synced folder.
        guard !items.contains(where: \.sensitive) else { say("not added, it looks like a password"); return }
        load()
        var out = text
        // A synced file is no place for a key.
        func words(_ i: ClipItem) -> String { paster.words(i, hidingKeys: prefs.leaveOutKeys) }
        let left = items.contains { words($0) != paster.text($0) }
        for i in items {
            var entry: String
            switch i.kind {
            case .file: entry = i.filePaths.map { "`\($0)`" }.joined(separator: "\n")
            case .image:
                let name = "\(Self.time()) \(i.id.uuidString.prefix(4)).png", folder = sibling("Scratchpad Images")
                guard let d = store.payload(for: i.id)?.first(PasteType.png), (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                      (try? d.write(to: folder.appendingPathComponent(name))) != nil else { say("the picture could not be added"); return }
                entry = "![](<Scratchpad Images/\(name)>)"
            case .pdf: say("a PDF cannot be added"); return
            case .code where words(i).trimmingCharacters(in: .whitespacesAndNewlines).contains("\n"): entry = Fence.block(words(i), language: i.language)
            default: entry = words(i)
            }
            if let p = i.page { entry += "\n\n[\(URL(string: p)?.host ?? "source")](\(p))" }
            out = Pad.appending(entry, to: out)
        }
        if let editor { editor.replaceAll(out) } else { edited(out) }
        save()
        say(problem != nil ? "not saved" : left ? "added to scratchpad, without the key" : "added to scratchpad")
    }

    // MARK: Window

    func toggle() { if isFocused { hide() } else { show() } }

    func show() {
        load()
        let p = panel ?? makePanel()
        panel = p
        p.appearance = Look.now.palettes.appearance
        editor?.restyle()
        let mouse = NSEvent.mouseLocation
        if !p.isVisible, let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }), !screen.frame.intersects(p.frame) || p.frame.origin == .zero {
            let a = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: a.midX - p.frame.width / 2, y: a.midY - p.frame.height / 2 + a.height * 0.06))
        }
        p.makeKeyAndOrderFront(nil)
        // The first time, the page joins the window only when it is laid out, and cannot take the keyboard before.
        p.contentView?.layoutSubtreeIfNeeded()
        if let editor { p.makeFirstResponder(editor); editor.restVim() }
        watch?.invalidate()
        watch = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.load() } }
    }

    func hide() {
        save()
        watch?.invalidate()
        panel?.orderOut(nil)
    }

    /// Pastes the selection, or the whole page, into the app behind.
    func pasteOut() {
        guard let editor else { return }
        let r = editor.selectedRange(), s = r.length > 0 ? (text as NSString).substring(with: r) : text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { NSSound.beep(); return }
        hide()
        // The app behind needs a moment to get the keyboard back.
        Task { try? await Task.sleep(for: .milliseconds(120)); paster.paste(text: s) }
    }

    /// The page without its window, for the demo pictures.
    func demo(_ s: String) -> PadView {
        text = s
        let v = PadTextView.make(self)
        editor = v
        v.show(s)
        answer = Pad.answer(s, at: (s as NSString).length)
        return PadView(pad: self, prefs: prefs)
    }

    private func makePanel() -> PadPanel {
        let p = PadPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 440), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = Capture.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.minSize = NSSize(width: 380, height: 220)
        p.sharingType = Capture.sharing
        let view = PadTextView.make(self)
        editor = view
        view.show(text)
        // Writing carries on after what is there.
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        view.useVim(prefs.scratchpadVim)
        let host = NSHostingView(rootView: PadView(pad: self, prefs: prefs))
        host.sizingOptions = []
        p.contentView = host
        if !p.setFrameUsingName("Scratchpad") { p.setFrameOrigin(.zero) }
        p.setFrameAutosaveName("Scratchpad")
        return p
    }

    /// A short message at the bottom of the screen, for things that happen without a window.
    /// Shows a password the user asked to see. It is kept out of screen sharing and recordings, and is not read aloud.
    func reveal(_ secret: String) { say(String(secret.prefix(600)), for: 10, isPrivate: true) }

    func say(_ message: String, for seconds: Double = 1.4, isPrivate: Bool = false) {
        toast?.orderOut(nil)
        guard let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        let host = NSHostingView(rootView: HStack(spacing: 8) { Text("❯").foregroundStyle(Ink.accent); Text(message).frame(maxWidth: isPrivate && message.count > 70 ? 560 : nil, alignment: .leading) }
            .font(Ink.mono(12)).foregroundStyle(Ink.text).padding(.horizontal, 18).padding(.vertical, 10).frame(minHeight: 38).modifier(GlassGround()).fixedSize())
        let size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(x: area.midX - size.width / 2, y: area.minY + 60, width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.appearance = Look.now.palettes.appearance
        p.contentView = host
        p.orderFrontRegardless()
        toast = p
        if isPrivate { p.sharingType = .none }
        if !isPrivate { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: message]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { p.orderOut(nil) } }
    }
}

/// Takes the keyboard without making Enma the active app, so the app behind stays ready for a paste.
final class PadPanel: NSPanel { override var canBecomeKey: Bool { true } }

struct PadView: View {
    @ObservedObject var pad: Scratchpad
    @ObservedObject var prefs: Preferences
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("❯").foregroundStyle(Ink.accent)
                Text("scratchpad")
                if let v = pad.vim { Text(v.mode.label).foregroundStyle(v.mode == .insert ? Ink.green : v.mode == .normal ? Ink.dim : Ink.orange) }
                Spacer()
                if let p = pad.problem { Text(p).foregroundStyle(Ink.red) } else {
                    let n = TextStats(pad.text).words
                    Text("\(n) \(n == 1 ? "word" : "words")").foregroundStyle(Ink.dim)
                }
            }
            .lineLimit(1).padding(.horizontal, 18).frame(height: 40)
            ZStack(alignment: .topLeading) {
                if let e = pad.editor { PadEditor(view: e) }
                if pad.text.isEmpty { Text(pad.vim.map { $0.mode != .insert } == true ? "Press i to write, or n on an item in the list" : "Type, or press n on an item in the list").foregroundStyle(Ink.dim).padding(.leading, 5).allowsHitTesting(false) }
            }
            .padding(.horizontal, 14)
            HStack(spacing: 12) {
                if let v = pad.vim, !v.keys.isEmpty { Text(v.keys).foregroundStyle(Ink.accent) }
                else if let v = pad.vim, v.mode != .insert { KeyHint("i", "write"); KeyHint("v", "select"); KeyHint("⌘↩", "paste"); KeyHint(":w", "save"); KeyHint(":q", "close") }
                else if let a = pad.answer { KeyHint("tab", "= \(a)") } else { KeyHint("⌘↩", "paste"); KeyHint("⌘L", "check"); KeyHint("⇧⌘↩", "archive"); KeyHint("esc", pad.vim == nil ? "close" : "commands") }
                Spacer(minLength: 0)
            }
            .font(Ink.mono(11)).lineLimit(1).padding(.horizontal, 18).frame(height: 38)
        }
        .font(Ink.mono(12)).foregroundStyle(Ink.text).tint(Ink.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(GlassGround())
        .id(prefs.look)
    }
}

private struct PadEditor: NSViewRepresentable {
    let view: PadTextView
    func makeNSView(context: Context) -> NSScrollView {
        // Reused when the look changes and SwiftUI builds the page again.
        let s = view.enclosingScrollView ?? NSScrollView()
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.scrollerStyle = .overlay
        if view.enclosingScrollView == nil { s.documentView = view }
        return s
    }
    func updateNSView(_ v: NSScrollView, context: Context) { view.restyle() }
}

final class PadTextView: NSTextView, NSTextViewDelegate {
    private(set) weak var pad: Scratchpad?
    var vim: VimEngine?
    let block = CursorBlock()
    /// True while a command's result is put on the page.
    var presenting = false

    static func make(_ pad: Scratchpad) -> PadTextView {
        let v = PadTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 300))
        v.pad = pad
        v.delegate = v
        v.isRichText = false
        v.allowsUndo = true
        v.drawsBackground = false
        v.usesFindBar = true
        v.isIncrementalSearchingEnabled = true
        // These change code and commands as they are typed.
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isVerticallyResizable = true
        v.autoresizingMask = [.width]
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        v.textContainer?.widthTracksTextView = true
        v.setAccessibilityLabel("Scratchpad")
        return v
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ s: String) {
        let at = min(selectedRange().location, (s as NSString).length)
        string = s
        setSelectedRange(NSRange(location: at, length: 0))
        undoManager?.removeAllActions()
        restyle()
        adopt()
    }

    private func apply(_ e: Pad.Edit) {
        guard shouldChangeText(in: e.range, replacementString: e.text) else { return }
        textStorage?.replaceCharacters(in: e.range, with: e.text)
        didChangeText()
        setSelectedRange(NSRange(location: e.cursor, length: 0))
        scrollRangeToVisible(selectedRange())
    }
    /// Can be undone, unlike `show`.
    func replaceAll(_ s: String) { apply(Pad.Edit(range: NSRange(location: 0, length: (string as NSString).length), text: s, cursor: (s as NSString).length)) }

    // MARK: Keys

    override func keyDown(with e: NSEvent) { if !takesVim(e) { super.keyDown(with: e) } }
    override func layout() { super.layout(); placeBlock() }

    override func insertNewline(_ sender: Any?) {
        if selectedRange().length == 0, let e = Pad.newline(string, at: selectedRange().location) { apply(e) } else { super.insertNewline(sender) }
    }
    override func insertTab(_ sender: Any?) {
        let at = selectedRange().location
        if selectedRange().length == 0, let a = Pad.answer(string, at: at) { insertText(" " + a, replacementRange: selectedRange()); return }
        if let e = Pad.indent(string, at: at, out: false) { apply(e) } else { insertText("  ", replacementRange: selectedRange()) }
    }
    override func insertBacktab(_ sender: Any?) { if let e = Pad.indent(string, at: selectedRange().location, out: true) { apply(e) } }
    override func cancelOperation(_ sender: Any?) { pad?.hide() }
    override func complete(_ sender: Any?) { pad?.hide() }

    /// Handled here because the app is not active, so its menu is not consulted.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard window?.firstResponder === self, flags.contains(.command), flags.isSubset(of: [.command, .shift]) else { return super.performKeyEquivalent(with: e) }
        let shift = flags.contains(.shift)
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "\r": if shift { pad?.archive() } else { pad?.pasteOut() }
        case "c": copy(nil)
        case "x": cut(nil)
        case "v": pasteAsPlainText(nil)
        case "a": selectAll(nil)
        case "z" where vim != nil:
            if vim?.mode == .insert { press("<Esc>") }
            press(shift ? "<C-r>" : "u")
        case "z": if shift { undoManager?.redo() } else { undoManager?.undo() }
        case "l": apply(Pad.toggleCheck(string, at: selectedRange().location))
        case "b": wrap("**")
        case "i": wrap("*")
        case "w": pad?.hide()
        case "f":
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }

    private func wrap(_ mark: String) {
        let r = selectedRange(), inner = (string as NSString).substring(with: r)
        apply(Pad.Edit(range: r, text: mark + inner + mark, cursor: r.location + (mark as NSString).length + (r.length > 0 ? r.length + (mark as NSString).length : 0)))
    }

    override func mouseDown(with e: NSEvent) {
        let i = characterIndexForInsertion(at: convert(e.locationInWindow, from: nil)), s = string as NSString
        let l = s.lineRange(for: NSRange(location: min(i, s.length), length: 0)), body = s.substring(with: l)
        if e.clickCount == 1, let r = body.range(of: #"^\s*[-*+] \[[ xX]\]"#, options: .regularExpression) {
            let box = NSRange(r, in: body)
            if (l.location + box.length - 3...l.location + box.length).contains(i) { apply(Pad.toggleCheck(string, at: i)); return }
        }
        super.mouseDown(with: e)
    }

    // MARK: Styling

    func textDidChange(_ n: Notification) { restyle(); pad?.edited(string); updateAnswer(); adopt() }
    func textViewDidChangeSelection(_ n: Notification) { updateAnswer(); adopt() }
    private func updateAnswer() {
        let r = selectedRange(), a = r.length == 0 ? Pad.answer(string, at: r.location) : nil
        if pad?.answer != a { pad?.answer = a }
    }

    private static let rules: [(NSRegularExpression, Int)] = [#"(?m)^(#{1,6}) .+$"#, #"\*\*[^*\n]+\*\*"#, #"(?m)^\s*(?:[-*+]|\d+[.)])(?= )"#, #"(?m)^\s*[-*+] \[[xX]\].*$"#, #"https?://[^\s)>\]]+"#, #"`[^`\n]+`"#, #"(?ms)^(`{3,})[^\n]*\n.*?^\1\s*?$"#, #"(?m)^>.*$"#]
        .enumerated().map { (try! NSRegularExpression(pattern: $1), $0) }

    func restyle() {
        guard let storage = textStorage else { return }
        let size = 13 * Look.now.scale, base = Ink.nsMono(size), bold = Ink.nsMono(size, bold: true)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        let plain: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: NSColor(Ink.text), .paragraphStyle: para]
        typingAttributes = plain
        insertionPointColor = vim.map { $0.mode != .insert } == true ? .clear : NSColor(Ink.accent)
        selectedTextAttributes = [.backgroundColor: NSColor(Ink.accent).withAlphaComponent(0.35)]
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(plain, range: all)
        // Styling runs on every key press, so very long pages stay plain.
        if storage.length < 60_000 {
            for (re, i) in Self.rules {
                re.enumerateMatches(in: storage.string, range: all) { m, _, _ in
                    guard let r = m?.range else { return }
                    switch i {
                    case 0: storage.addAttributes([.font: Ink.nsMono(size + max(0, 5 - 2 * CGFloat(m!.range(at: 1).length)), bold: true), .foregroundColor: NSColor(Ink.accent)], range: r)
                    case 1: storage.addAttribute(.font, value: bold, range: r)
                    case 2: storage.addAttribute(.foregroundColor, value: NSColor(Ink.accent), range: r)
                    case 3: storage.addAttributes([.foregroundColor: NSColor(Ink.dim), .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: r)
                    case 4: storage.addAttribute(.foregroundColor, value: NSColor(Ink.cyan), range: r)
                    case 5: storage.addAttribute(.foregroundColor, value: NSColor(Ink.green), range: r)
                    case 6: storage.setAttributes([.font: base, .foregroundColor: NSColor(Ink.green), .paragraphStyle: para], range: r)
                    default: storage.addAttribute(.foregroundColor, value: NSColor(Ink.dim), range: r)
                    }
                }
            }
        }
        storage.endEditing()
    }
}
