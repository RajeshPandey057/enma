import Foundation

/// What kind of app a paste is about to land in.
public enum Destination: String, Sendable {
    case terminal, chat, document, markdown, spreadsheet, agent, claude, codex, other

    public init(bundleID: String?) {
        self = Self.known.first { $0.value.contains(bundleID ?? "") }?.key ?? .other
    }

    private static let known: [Destination: Set<String>] = [
        .terminal: ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                    "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"],
        .chat: ["com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams"],
        .document: ["com.apple.mail", "com.apple.Notes", "com.apple.iWork.Pages", "com.apple.Pages", "com.apple.TextEdit", "com.microsoft.Word",
                    "com.microsoft.Outlook", "com.microsoft.onenote.mac"],
        .markdown: ["md.obsidian", "abnerworks.Typora", "net.shinyfrog.bear", "pro.writer.mac", "com.logseq.logseq"],
        .agent: ["com.anthropic.claudefordesktop", "com.t3tools.t3code", "com.openai.chat", "com.openai.codex"],
        .spreadsheet: ["com.microsoft.Excel", "com.apple.iWork.Numbers", "com.apple.Numbers"],
    ]
}

/// Adapts a paste to its destination with fixed rules. Anything not listed here is pasted exactly as copied.
public struct PasteFit: Equatable, Sendable {
    public enum Change: Equatable, Sendable { case text(String), html(String, plain: String) }
    /// Shown before pasting, so the change is never a surprise.
    public let note: String
    public let change: Change

    public static func make(_ text: String, kind: ClipKind, paths: [String] = [], language: String? = nil, for d: Destination) -> PasteFit? {
        if kind == .file, d == .claude {
            // Claude Code reads a file that is mentioned this way.
            return PasteFit(note: "as a mention", change: .text(mentions(paths)))
        }
        if kind == .file {
            let quoted = paths.map(shellQuoted).joined(separator: " ")
            return [.terminal, .codex].contains(d) && quoted != paths.joined(separator: "\n") ? PasteFit(note: "quoted path", change: .text(quoted)) : nil
        }
        guard kind != .image, kind != .pdf, !text.isEmpty else { return nil }
        switch d {
        case .terminal:
            var s = text
            while let last = s.last, last.isNewline { s.removeLast() }
            let lines = s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            // Commands copied from instructions often carry the prompt.
            if lines.allSatisfy({ $0.hasPrefix("$ ") }) {
                return PasteFit(note: "without $", change: .text(lines.map { String($0.dropFirst(2)) }.joined(separator: "\n")))
            }
            return s != text && !s.isEmpty ? PasteFit(note: "without final return", change: .text(s)) : nil
        case .chat, .document:
            switch TextFormat.of(text) {
            case .markdown:
                return Markdown.html(text, chat: d == .chat).map { PasteFit(note: "formatted", change: .html($0, plain: text)) }
            case .code where d == .chat, .json where d == .chat:
                return PasteFit(note: "code block", change: .html("<pre><code>" + Markdown.escape(text) + "</code></pre>", plain: text))
            default: return nil
            }
        case .markdown:
            guard [.csv, .tsv].contains(TextFormat.of(text)), let t = Table.parse(text) else { return nil }
            return PasteFit(note: "table", change: .text(t.markdown))
        case .spreadsheet:
            guard TextFormat.of(text) == .csv, let t = Table.parse(text) else { return nil }
            return PasteFit(note: "in cells", change: .text(t.tabSeparated))
        case .agent, .claude, .codex:
            // One line reads well as it is. Several lines lose their shape without a fence.
            guard text.trimmed.contains(where: \.isNewline), !text.contains("```"), language != nil || kind == .code || TextFormat.of(text) == .json,
                  language != "markdown", language != "plaintext" else { return nil }
            return PasteFit(note: "code block", change: .text(Fence.block(text, language: language ?? (TextFormat.of(text) == .json ? "json" : nil))))
        case .other: return nil
        }
    }

    /// The way coding agents and their editors take files.
    public static func mentions(_ paths: [String]) -> String { paths.map { $0.contains(where: \.isWhitespace) ? "@\"\($0)\"" : "@\($0)" }.joined(separator: " ") + " " }

    public static func shellQuoted(_ s: String) -> String {
        s.range(of: #"^[A-Za-z0-9_./~+@%:,=-]+$"#, options: .regularExpression) != nil ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
