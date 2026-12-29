import AppKit
import EnmaCore

/// Vim in the scratchpad, when it is turned on. Writing stays with macOS, so input methods, dictation and lists work.
/// The other modes belong to the engine, and the page shows what it says.
extension PadTextView {
    struct VimState: Equatable { var mode = VimEngine.Mode.normal, keys = "" }

    func useVim(_ on: Bool) {
        guard on != (vim != nil) else { return }
        allowsUndo = !on
        undoManager?.removeAllActions()
        if on {
            var v = VimEngine(string, cursor: selectedRange().location)
            v.readClipboard = { NSPasteboard.general.string(forType: .string) ?? "" }
            v.writeClipboard = { NSPasteboard.general.clearContents(); NSPasteboard.general.setString($0, forType: .string) }
            vim = v
        } else { vim = nil }
        reflect()
    }
    /// Each opening starts in normal mode.
    func restVim() { if vim?.mode == .insert { press("<Esc>") } else { adopt() } }

    /// True when the key was a command.
    func takesVim(_ e: NSEvent) -> Bool {
        guard let mode = vim?.mode, !e.modifierFlags.contains(.command), let k = Self.name(e) else { return false }
        if mode == .insert, k != "<Esc>" || hasMarkedText() { return false }
        press(k)
        return true
    }

    func press(_ k: String) {
        guard vim != nil else { return }
        if vim!.mode == .insert { vim!.sync(string, cursor: selectedRange().location) }
        vim!.key(k)
        presenting = true
        if let e = Self.change(from: string as NSString, to: vim!.text as NSString), shouldChangeText(in: e.0, replacementString: e.1) {
            textStorage?.replaceCharacters(in: e.0, with: e.1)
            didChangeText()
        }
        setSelectedRange(vim!.selection ?? NSRange(location: vim!.cursor, length: 0))
        presenting = false
        scrollRangeToVisible(NSRange(location: vim!.cursor, length: 0))
        reflect()
        let asked = vim!.request
        vim!.request = nil
        switch asked {
        case .save: pad?.save()
        case .close: pad?.hide()
        case nil: break
        }
    }

    /// Follows a click, a paste or any other change that did not come from a command.
    func adopt() {
        guard !presenting, vim != nil, vim!.mode != .insert else { return }
        while vim!.mode != .normal || !vim!.pending.isEmpty { vim!.key("<Esc>") }
        let r = selectedRange()
        vim!.sync(string, cursor: r.location)
        vim!.select(r)
        reflect()
    }

    private func reflect() {
        let now = vim.map { VimState(mode: $0.mode, keys: $0.pending.map { $0.count > 1 && $0 != "<CR>" ? "^" : $0 }.joined()) }
        if pad?.vim != now { pad?.vim = now }
        insertionPointColor = now == nil || now?.mode == .insert ? NSColor(Ink.accent) : .clear
        placeBlock()
    }

    func placeBlock() {
        guard let v = vim, v.mode != .insert, let window else { block.isHidden = true; return }
        let s = string as NSString, at = min(v.cursor, s.length)
        let isEnd = at == s.length || s.character(at: at) == 10
        let one = isEnd ? NSRange(location: at, length: 0) : s.rangeOfComposedCharacterSequence(at: at)
        var r = convert(window.convertFromScreen(firstRect(forCharacterRange: one, actualRange: nil)), from: nil)
        let least = Ink.nsMono(13 * Look.now.scale).maximumAdvancement.width
        if r.width < 2 { r.size.width = least }
        if block.superview == nil { block.wantsLayer = true; addSubview(block) }
        block.layer?.backgroundColor = NSColor(Ink.accent).withAlphaComponent(0.45).cgColor
        block.frame = r
        block.isHidden = false
    }

    private static func name(_ e: NSEvent) -> String? {
        switch e.keyCode {
        case 53: return "<Esc>"
        case 36, 76: return "<CR>"
        case 51: return "<BS>"
        case 117: return "<Del>"
        case 123: return "<Left>"
        case 124: return "<Right>"
        case 125: return "<Down>"
        case 126: return "<Up>"
        case 115: return "<Home>"
        case 119: return "<End>"
        case 48: return "<Tab>"
        default: break
        }
        if e.modifierFlags.contains(.control) {
            guard let c = e.charactersIgnoringModifiers?.lowercased(), c.count == 1 else { return nil }
            return c == "[" ? "<Esc>" : "<C-\(c)>"
        }
        // Page up and the like have private characters, and stay with macOS.
        guard let c = e.characters, let u = c.unicodeScalars.first, c.count == 1, !(0xF700...0xF8FF).contains(u.value) else { return nil }
        return c
    }

    /// The smallest edit that turns one text into the other, so the page keeps its place and style.
    static func change(from a: NSString, to b: NSString) -> (NSRange, String)? {
        guard !a.isEqual(to: b as String) else { return nil }
        let most = min(a.length, b.length)
        var head = 0, tail = 0
        while head < most, a.character(at: head) == b.character(at: head) { head += 1 }
        while tail < most - head, a.character(at: a.length - 1 - tail) == b.character(at: b.length - 1 - tail) { tail += 1 }
        // Half an emoji is not text.
        if head > 0, UTF16.isLeadSurrogate(a.character(at: head - 1)) { head -= 1 }
        if tail > 0, UTF16.isTrailSurrogate(a.character(at: a.length - tail)) { tail -= 1 }
        return (NSRange(location: head, length: a.length - head - tail), b.substring(with: NSRange(location: head, length: b.length - head - tail)))
    }
}

extension VimEngine.Mode {
    var label: String { switch self { case .normal: "normal"; case .insert: "insert"; case .visual: "visual"; case .visualLine: "visual line" } }
}

/// The block that marks the character a command acts on.
final class CursorBlock: NSView {
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}
