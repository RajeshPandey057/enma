import AppKit
import EnmaCore

/// Puts items on the clipboard, fits them to the app in front, and presses ⌘V.
@MainActor final class Paster {
    private let store: HistoryStore
    private let monitor: ClipboardMonitor
    private let prefs: Preferences
    /// Lets the keyboard test stand in for another app. Only honoured with a throwaway history.
    var testDestination: Destination?
    let context = FrontContext()
    var isPadFocused: () -> Bool = { false }

    init(store: HistoryStore, monitor: ClipboardMonitor, prefs: Preferences) { self.store = store; self.monitor = monitor; self.prefs = prefs }

    private var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    private var destination: Destination {
        if isPadFocused() { return .markdown }
        let d = testDestination ?? Destination(bundleID: front?.bundleIdentifier)
        guard d == .terminal, let front = context.ghostty else { return d }
        // Vim takes text exactly as it is. The terminal rules are for a command line.
        return front.vim != nil ? .other : front.agent?.destination ?? d
    }
    private static func takesPictures(_ d: Destination) -> Bool { d == .claude || d == .codex }

    func text(_ item: ClipItem) -> String {
        item.kind == .file ? item.filePaths.joined(separator: "\n") : store.payload(for: item.id)?.string ?? item.text
    }

    /// A photo from a phone is a file in a folder that macOS keeps closed to other apps. Only the app that gets the original paste may open it,
    /// so it is pasted without writing the clipboard again, and is out of reach once something else was copied.
    enum Loan { case none, here, gone }
    func loan(_ items: [ClipItem]) -> Loan {
        guard items.contains(where: { $0.kind == .file && $0.filePaths.contains { $0.contains("/shared-pasteboard/items/") && !FileManager.default.isReadableFile(atPath: $0) } }) else { return .none }
        return items.count == 1 && monitor.stillHolds(items[0]) ? .here : .gone
    }

    /// How the items would be fitted to the app in front, judged from the start of the text so it is quick enough for every key press.
    func note(for items: [ClipItem]) -> String? {
        guard let item = items.first, !items.contains(where: \.sensitive), items.count == 1 || items.allSatisfy({ $0.kind == .file }) else { return nil }
        switch loan(items) {
        case .here: return "as the phone sent it"
        case .gone: return "gone, copy it on the phone again"
        case .none: break
        }
        let d = destination, name = isPadFocused() ? "scratchpad" : d == .claude ? "claude code" : d == .codex ? "codex" : front?.localizedName?.lowercased() ?? "here"
        if item.kind == .image, Self.takesPictures(d) { return "\(name): as a file" }
        return PasteFit.make(item.text, kind: item.kind, paths: items.flatMap(\.filePaths), language: item.language, for: d).map { "\(name): \($0.note)" }
    }

    /// The text as it will be pasted. An item that is itself a password always arrives as copied.
    func words(_ i: ClipItem, hidingKeys: Bool) -> String {
        let s = text(i)
        return hidingKeys && !i.sensitive && i.kind != .file && !Secrets.inside(s).isEmpty ? Secrets.hidden(s) : s
    }

    /// Pastes what was copied. Fitting is asked for, and keys inside longer text are left out unless the user keeps them. Returns the kinds of key left out.
    @discardableResult func paste(_ items: [ClipItem], fitted: Bool? = nil, hidingKeys: Bool? = nil) -> [String] {
        guard let first = items.first else { return [] }
        let hiding = hidingKeys ?? prefs.leaveOutKeys
        defer { store.notePaste(items.map(\.id), into: front?.localizedName) }
        switch loan(items) {
        case .here: deliver(nil); return []
        case .gone: NSSound.beep(); return []
        case .none: break
        }
        guard let parts = parts(items, fitted: fitted ?? prefs.smartPaste, hidingKeys: hiding) else { NSSound.beep(); return [] }
        if items.count == 1, let original = store.payload(for: first.id), parts != [original] {
            // The original then goes back on the clipboard, so ⌘V still pastes exactly what was copied.
            deliver(parts) { [monitor] in
                if monitor.isLastWriteOurs { _ = monitor.put(original) }
            }
        } else { deliver(parts) }
        return hiding ? items.filter { !$0.sensitive && ![.image, .pdf, .file].contains($0.kind) }.flatMap { Secrets.inside(text($0)) } : []
    }

    /// What will be pasted, one part for each ⌘V. Nil when an item is no longer there.
    func parts(_ items: [ClipItem], fitted: Bool, hidingKeys: Bool) -> [ClipPayload]? {
        let d = destination
        func words(_ i: ClipItem) -> String { self.words(i, hidingKeys: hidingKeys) }
        func fit(_ s: String, _ kind: ClipKind, _ paths: [String] = [], _ language: String? = nil) -> ClipPayload? {
            // A password must arrive exactly as it was copied.
            guard fitted, !items.contains(where: \.sensitive) else { return nil }
            return PasteFit.make(s, kind: kind, paths: paths, language: language, for: d).map { payload($0.change, d) }
        }
        /// A terminal cannot take a picture, but the agents in it read one from its path.
        func picture(_ item: ClipItem, _ p: ClipPayload) -> ClipPayload? {
            guard item.kind == .image, fitted, Self.takesPictures(d), let png = p.first(PasteType.png), let u = TempFiles.write(png, "copied.png") else { return nil }
            return ClipReader.text(u.path + " ")
        }
        if !items.isEmpty, items.allSatisfy({ $0.kind == .file }) {
            let paths = items.flatMap(\.filePaths)
            return [fit("", .file, paths) ?? (prefs.filesAsPath ? ClipReader.text(paths.joined(separator: "\n")) : ClipReader.files(paths))]
        }
        if items.count == 1, let item = items.first {
            guard let original = store.payload(for: item.id) else { return nil }
            if [.image, .pdf].contains(item.kind) { return [picture(item, original) ?? original] }
            return [fit(words(item), item.kind, [], item.language) ?? (words(item) == text(item) ? original : ClipReader.text(words(item)))]
        }
        // Neighbouring text goes in one paste, and so do neighbouring files. Pictures need one each.
        var parts: [ClipPayload] = [], lines: [String] = [], files: [String] = []
        func flush() {
            if !files.isEmpty { parts.append(ClipReader.files(files)); files = [] }
            guard !lines.isEmpty else { return }
            let joined = lines.joined(separator: "\n")
            parts.append(fit(joined, .text) ?? ClipReader.text(joined))
            lines = []
        }
        for item in items {
            if item.kind == .image || item.kind == .pdf {
                flush()
                if let p = store.payload(for: item.id) { parts.append(picture(item, p) ?? p) }
            } else if item.kind == .file, !prefs.filesAsPath {
                if !lines.isEmpty { flush() }
                files += item.filePaths
            } else {
                if !files.isEmpty { flush() }
                lines.append(words(item))
            }
        }
        flush()
        return parts
    }

    /// One piece of an item. The item itself goes back with `putBack` when all pieces are done.
    func paste(part: Part) { deliver([ClipReader.text(part.value)]) }
    /// Does nothing if something else was copied since.
    func putBack(_ item: ClipItem) {
        if monitor.isLastWriteOurs, let original = store.payload(for: item.id) { _ = monitor.put(original) }
    }

    /// Text that is not in the history, such as a page from the scratchpad.
    func paste(text s: String) {
        deliver([(prefs.smartPaste ? PasteFit.make(s, kind: .text, for: destination).map { payload($0.change, destination) } : nil) ?? ClipReader.text(s)])
    }

    func payload(_ change: PasteFit.Change, _ d: Destination = .document) -> ClipPayload {
        switch change {
        case .text(let s): return ClipReader.text(s)
        case .html(let html, let plain):
            var entry = [PasteType.text: Data(plain.utf8), PasteType.html: Data(("<meta charset=\"utf-8\">" + html).utf8)]
            // Mac apps such as Pages and TextEdit read RTF rather than HTML.
            if d == .document, let rich = try? NSAttributedString(data: entry[PasteType.html]!, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil),
               let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length)) { entry[PasteType.rtf] = rtf }
            return ClipPayload(items: [entry])
        }
    }

    /// Stops if the user switches app part-way, leaving the current part on the clipboard.
    /// Without parts, it pastes what is on the clipboard already.
    func deliver(_ parts: [ClipPayload]?, to target: pid_t? = nil, then: (@MainActor () -> Void)? = nil) {
        let target = target ?? front?.processIdentifier
        Task {
            for (i, part) in (parts.map { $0.map(Optional.some) } ?? [nil]).enumerated() {
                // Apps read the clipboard a moment after ⌘V, so parts must not overwrite each other early.
                if i > 0 { try? await Task.sleep(for: .milliseconds(350)) }
                if let part, !monitor.put(part) { NSSound.beep(); return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return }
                // Gives the target app time to notice that ⌥ was released.
                if i == 0 { try? await Task.sleep(for: .milliseconds(40)) }
                HotkeyTap.postPaste()
            }
            if let then {
                try? await Task.sleep(for: .milliseconds(700))
                then()
            }
        }
    }
}
