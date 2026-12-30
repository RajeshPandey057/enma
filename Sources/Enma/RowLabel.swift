import AppKit
import EnmaCore
import SwiftUI

/// The words on a row: the part that identifies the item is bright, its location is dim, and search hits are coloured.
enum RowLabel {
    static func make(_ item: ClipItem, selected: Bool, words: [String]) -> (main: Text, rest: Text?) {
        if item.sensitive { return (Text("••••••"), nil) }
        var (main, rest) = parts(item)
        // Say why an item matched when the word is not in its title, for example inside a picture.
        if let word = words.first, !words.contains(where: { has(main, $0) || has(rest, $0) }),
           let found = excerpt([item.imageText ?? "", item.text].joined(separator: "\n"), around: word) { rest = found }
        // A hit far along a link would otherwise be cut off.
        if item.kind == .link, let word = words.first, !has(main, word), let r = rest.range(of: word, options: loose),
           rest.distance(from: rest.startIndex, to: r.lowerBound) > 16 { rest = excerpt(rest, around: word) ?? rest }
        return (Text(mark(main, words, selected ? Ink.text : Ink.soft)), rest.isEmpty ? nil : Text(mark(rest, words, Ink.dim)))
    }

    private static func parts(_ item: ClipItem) -> (String, String) {
        if item.kind == .file, let path = item.filePaths.first {
            let folder = (path as NSString).deletingLastPathComponent.abbreviated
            return item.filePaths.count > 1 ? ("\(item.filePaths.count) files", folder) : ((path as NSString).lastPathComponent, folder)
        }
        guard item.kind == .link else { return (item.title, "") }
        let bare = item.title.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        guard let slash = bare.firstIndex(of: "/"), bare.index(after: slash) < bare.endIndex else { return (bare, "") }
        return (String(bare[..<slash]), String(bare[slash...]))
    }

    private static let loose: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    private static func has(_ s: String, _ word: String) -> Bool { s.range(of: word, options: loose) != nil }

    private static func excerpt(_ s: String, around word: String) -> String? {
        guard let r = s.range(of: word, options: loose) else { return nil }
        let start = s.index(r.lowerBound, offsetBy: -12, limitedBy: s.startIndex) ?? s.startIndex
        let end = s.index(r.upperBound, offsetBy: 40, limitedBy: s.endIndex) ?? s.endIndex
        return "…" + s[start..<end].replacingOccurrences(of: "\n", with: " ")
    }

    private static func mark(_ s: String, _ words: [String], _ color: Color) -> AttributedString {
        // Rows show one line, so a long title is cut before it is styled.
        var out = AttributedString(s.prefix(300))
        out.foregroundColor = color
        for word in words {
            if let r = out.range(of: word, options: loose) {
                out[r].foregroundColor = Ink.accent
                out[r].underlineStyle = .single
            }
        }
        return out
    }
}

/// Decoded once, not on every redraw. The system empties it when memory is short.
@MainActor enum Thumbnails {
    private static let cache: NSCache<NSUUID, NSImage> = { let c = NSCache<NSUUID, NSImage>(); c.countLimit = 40; return c }()
    static func image(_ item: ClipItem) -> NSImage? {
        if let known = cache.object(forKey: item.id as NSUUID) { return known }
        guard let image = item.thumbnail.flatMap(NSImage.init(data:)) else { return nil }
        cache.setObject(image, forKey: item.id as NSUUID)
        return image
    }
}

/// Icons of the apps things were copied from. Looked up once per app.
@MainActor enum AppIcons {
    private static var cache: [String: NSImage?] = [:]
    static func icon(_ bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let known = cache[bundleID] { return known }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleID] = .some(image)
        return image
    }
}

/// A key and what it does.
struct KeyHint: View {
    let key: String
    let label: String
    var warning = false
    init(_ key: String, _ label: String, warning: Bool = false) { self.key = key; self.label = label; self.warning = warning }
    var body: some View {
        HStack(spacing: 5) {
            KeyCap(key)
            Text(label).foregroundStyle(warning ? Ink.orange : Ink.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

struct KeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(Ink.mono(10, .semibold)).foregroundStyle(Ink.text)
            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
            .background(Ink.text.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Ink.text.opacity(0.14), lineWidth: 0.5))
    }
}

/// Every key, for the "?" list and for Settings.
@MainActor enum KeyList {
    /// Off, the two keys for marking are left out.
    static var marking = true
    static var all: [(key: String, icon: String, label: String)] { [
        ("\(KeyCombo.open.name)  ⇧\(KeyCombo.open.name)", "arrow.up.arrow.down", "next, previous, and back from a side list"), ("↑  ↓", "arrow.up.and.down", "move, in every list"), ("\(KeyCombo.open.modifiers) up", "arrow.down.doc", "paste"), ("tab", "arrow.left.and.right.text.vertical", "fit the paste to the app, when it can"),
        ("hold \(KeyCombo.open.name)", "checklist", "mark several, paste together"), ("m", "checkmark.circle", "mark one"),
        ("space", "eye", "preview"), ("space space", "pin.square", "keep the preview on screen"), ("f", "magnifyingglass", "search, then tab filters by type"),
        ("x", "wrench.and.screwdriver", "tools for this item"), (".", "arrow.clockwise", "the last tool again"), ("d", "info.circle", "details"), ("a", "sparkles", "ask AI, with your own prompts"), ("s", "text.quote", "snippets"),
        ("n", "note.text.badge.plus", "add to the scratchpad"), ("w", "link", "open every web link in it"), ("o", "arrow.up.forward.app", "open in its app"), ("r", "list.number", "paste several, or the lines of one, one per field"),
        ("u", "key", "keep a key that would be left out"), ("e", "wand.and.rays", "teach by example"), ("|", "terminal", "run a command on it"), ("t", "point.topleft.down.to.point.bottomright.curvepath", "work trail"),
        ("p", "pin", "pin"), ("⌫", "trash", "delete"), ("\(KeyCombo.open.clearing.symbol) ⌫", "trash.slash", "clear the history, asks first"), ("z", "arrow.uturn.backward", "undo delete"), ("?", "keyboard", "this list"), ("esc", "xmark", "back, or close"),
    ].filter { marking || !["checklist", "checkmark.circle"].contains($0.1) } }
    static var rows: [RingAction] { all.map { k in
        var a = RingAction(k.key, preview: k.label) { .done }
        a.icon = k.icon
        return a
    } }
}

/// The main facts about an item, in one line under its preview.
struct FactLine: View {
    let facts: [Field]
    var body: some View {
        let parts = facts.filter { !["Copied", "Last pasted"].contains($0.name) }.map { ["Words", "Characters", "Lines"].contains($0.name) ? "\($0.value) \($0.name.lowercased())" : $0.value }
        VStack(alignment: .leading, spacing: 3) {
            if !parts.isEmpty { Text(parts.joined(separator: "  ·  ")) }
            HStack(spacing: 12) {
                ForEach(facts.filter { ["Copied", "Last pasted"].contains($0.name) }, id: \.name) { Text("\($0.name.lowercased()) \($0.value)") }
            }
        }
        .font(Ink.mono(10.5)).foregroundStyle(Ink.dim).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
