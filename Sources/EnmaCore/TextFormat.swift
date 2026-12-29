import Foundation

/// How a piece of text is written, judged from its shape.
public enum TextFormat: String, Sendable {
    case plain, markdown, csv, tsv, json, code, link, color

    public var label: String {
        switch self {
        case .plain: "Plain text"
        case .markdown: "Markdown"
        case .csv: "CSV"
        case .tsv: "Tab-separated table"
        case .json: "JSON"
        case .code: "Code"
        case .link: "Link"
        case .color: "Colour"
        }
    }

    public static func of(_ raw: String) -> TextFormat {
        let s = String(raw.prefix(20_000)).trimmed
        if Classifier.rgb(from: s) != nil { return .color }
        if Classifier.isLink(s) { return .link }
        if Transforms.json(raw, pretty: false) != nil { return .json }
        let code = Classifier.looksLikeCode(s)
        // Code can contain a few Markdown marks, such as "#" comments, so it needs stronger proof.
        if markdownScore(s) >= (code ? 4 : 2) { return .markdown }
        if code { return .code }
        if Table.parse(s, separator: "\t") != nil { return .tsv }
        if Table.parse(s, separator: ",") != nil { return .csv }
        return .plain
    }

    static func markdownScore(_ s: String) -> Int {
        func has(_ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
        func count(_ p: String) -> Int { Details.matches(p, s).count }
        var score = 0
        if has(#"(?m)^\s*(```|~~~)"#) { score += 2 }
        if has(#"(?m)^\s*\|?\s*:?-{3,}:?\s*\|"#) { score += 2 }
        if has(#"\[[^\]\n]+\]\([^)\s]+\)"#) { score += 2 }
        if has(#"(\*\*|__)[^\s*_][^\n]*?\1"#) { score += 2 }
        if has(#"(?m)^#{1,6} \S"#) { score += s.contains("\n") ? 2 : 1 }
        if has(#"(?m)^\s*[-*+] \[[ xX]\] "#) { score += 2 }
        // "- name: value" is YAML, not a list.
        let bullets = count(#"(?m)^\s*[-*+] \S"#), yaml = count(#"(?m)^\s*(- )?[\w.-]+:(\s|$)"#)
        if bullets >= 2, yaml < bullets { score += 2 }
        if count(#"(?m)^\s*\d{1,3}\. \S"#) >= 2 { score += 2 }
        if has(#"`[^`\n]+`"#) { score += 1 }
        if has(#"(?m)^> \S"#) { score += 1 }
        return score
    }
}

public struct TextStats: Equatable, Sendable {
    public let words: Int, characters: Int, lines: Int
    public init(_ s: String) {
        var words = 0
        s.enumerateSubstrings(in: s.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        self.words = words
        characters = s.count
        lines = s.isEmpty ? 0 : s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
    }
}

/// Rows and columns from CSV or tab-separated text.
public struct Table: Equatable, Sendable {
    public let rows: [[String]]

    /// Nil unless every row has the same number of columns, so ordinary sentences with commas are not taken for a table.
    public static func parse(_ s: String, separator: Character) -> Table? {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        let c = Array(s)
        var i = 0
        func endRow() { row.append(cell); cell = ""; if row != [""] { rows.append(row) }; row = [] }
        while i < c.count {
            let ch = c[i]
            if quoted {
                if ch == "\"" { if i + 1 < c.count, c[i + 1] == "\"" { cell.append("\""); i += 1 } else { quoted = false } } else { cell.append(ch) }
            } else if ch == "\"", cell.isEmpty { quoted = true
            } else if ch == separator { row.append(cell); cell = ""
            } else if ch.isNewline { endRow()
            } else { cell.append(ch) }
            i += 1
        }
        endRow()
        guard !quoted, let n = rows.first?.count, n >= 2, rows.count >= 2, rows.allSatisfy({ $0.count == n }) else { return nil }
        if separator == "," {
            // Two lines with one comma each is more often prose than data.
            guard n > 2 || rows.count > 2, rows.joined().allSatisfy({ $0.count <= 80 }) else { return nil }
        }
        return Table(rows: rows)
    }

    public static func parse(_ s: String) -> Table? { parse(s.trimmed, separator: "\t") ?? parse(s.trimmed, separator: ",") }

    public var tabSeparated: String {
        rows.map { $0.map { $0.contains(where: { $0 == "\t" || $0.isNewline || $0 == "\"" }) ? "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : $0 }.joined(separator: "\t") }.joined(separator: "\n")
    }

    public var markdown: String {
        func line(_ r: [String]) -> String { "| " + r.map { $0.trimmed.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |" }
        return ([line(rows[0]), "|" + rows[0].map { _ in " --- |" }.joined()] + rows.dropFirst().map(line)).joined(separator: "\n")
    }

    /// Columns lined up with spaces, for places that cannot show a table.
    public var aligned: String {
        let widths = rows[0].indices.map { i in rows.map { $0[i].count }.max() ?? 0 }
        return rows.map { r in
            var line = zip(r, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }.joined(separator: "  ")
            while line.last == " " { line.removeLast() }
            return line
        }.joined(separator: "\n")
    }
}
