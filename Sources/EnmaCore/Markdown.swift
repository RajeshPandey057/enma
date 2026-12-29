import Foundation

/// Markdown to HTML and to unmarked text. Parsing is done by Foundation.
public enum Markdown {
    /// `chat` avoids headings and tables, which chat apps do not have.
    public static func html(_ source: String, chat: Bool = false) -> String? {
        guard let blocks = blocks(source) else { return nil }
        var out = "", open: [(id: Int, close: String)] = []
        var i = 0
        while i < blocks.count {
            let b = blocks[i]
            var path = b.path
            // Tables are drawn whole, because Foundation leaves out empty cells.
            if let t = path.firstIndex(where: { if case .table = $0.kind { true } else { false } }) {
                let id = path[t].identity
                let cells = blocks[i...].prefix { $0.path.contains { $0.identity == id } }
                path = Array(path[..<t])
                sync(&open, path, &out, chat)
                out += table(Array(cells), chat)
                i += cells.count
                continue
            }
            sync(&open, path, &out, chat)
            out += b.spans.map { span($0, inCode: b.isCode) }.joined()
            i += 1
        }
        sync(&open, [], &out, chat)
        return out
    }

    /// The words without the marks.
    public static func plain(_ source: String) -> String {
        guard let blocks = blocks(source) else { return source }
        var out = "", lastItem: Int?, lastList: Int?, lastRow: Int?
        for b in blocks {
            var prefix = "", tight = false
            let items = b.path.filter { if case .listItem = $0.kind { true } else { false } }
            if let item = items.last {
                let depth = String(repeating: "  ", count: items.count - 1)
                if item.identity != lastItem, case .listItem(let n) = item.kind {
                    let list = b.path.last { $0.kind == .orderedList || $0.kind == .unorderedList }
                    prefix = depth + (list?.kind == .orderedList ? "\(n). " : "- ")
                    tight = lastList == b.path.first?.identity
                } else { prefix = depth + "  "; tight = true }
            }
            lastItem = items.last?.identity
            lastList = items.isEmpty ? nil : b.path.first?.identity
            let row = b.path.last { if case .tableRow = $0.kind { true } else { $0.kind == .tableHeaderRow } }
            let text = b.spans.map { $0.breaks ? "\n" : $0.text }.joined().trimmingCharacters(in: .newlines)
            if let row, row.identity == lastRow { out += "\t" + text; continue }
            if row != nil, lastRow != nil { tight = true }
            lastRow = row?.identity
            if !out.isEmpty { out += tight ? "\n" : "\n\n" }
            out += prefix + text
        }
        return out
    }

    /// One line without bold, code and link marks. What starts the line stays.
    static func inline(_ source: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)).map { String($0.characters) } ?? source
    }

    // MARK: Structure

    private struct Span { let text: String, style: InlinePresentationIntent, link: URL?; var breaks: Bool { style.contains(.softBreak) || style.contains(.lineBreak) } }
    private struct Block {
        let path: [PresentationIntent.IntentType]
        var spans: [Span]
        var isCode: Bool { path.contains { if case .codeBlock = $0.kind { true } else { false } } }
    }

    private static func blocks(_ source: String) -> [Block]? {
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: source, options: options) else { return nil }
        var out: [Block] = []
        for run in parsed.runs {
            // Outermost first.
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            let span = Span(text: String(parsed[run.range].characters), style: run.inlinePresentationIntent ?? [], link: run.link)
            if let last = out.last, last.path.map(\.identity) == path.map(\.identity) { out[out.count - 1].spans.append(span) } else { out.append(Block(path: path, spans: [span])) }
        }
        return out
    }

    private static func sync(_ open: inout [(id: Int, close: String)], _ path: [PresentationIntent.IntentType], _ out: inout String, _ chat: Bool) {
        var same = 0
        while same < open.count, same < path.count, open[same].id == path[same].identity { same += 1 }
        while open.count > same { out += open.removeLast().close }
        for (i, c) in path.enumerated().dropFirst(same) {
            let inItem = i > 0 && { if case .listItem = path[i - 1].kind { true } else { false } }()
            let (start, end): (String, String) = switch c.kind {
            // A paragraph inside a list item would add a blank line in most apps.
            case .paragraph: inItem ? ("", "") : ("<p>", "</p>")
            case .header(let n): chat ? ("<p><b>", "</b></p>") : ("<h\(n)>", "</h\(n)>")
            case .orderedList: ("<ol>", "</ol>")
            case .unorderedList: ("<ul>", "</ul>")
            case .listItem: ("<li>", "</li>")
            case .codeBlock: ("<pre><code>", "</code></pre>")
            case .blockQuote: ("<blockquote>", "</blockquote>")
            case .thematicBreak: chat ? ("", "") : ("<hr>", "")
            default: ("", "")
            }
            out += start
            open.append((c.identity, end))
        }
    }

    private static func table(_ cells: [Block], _ chat: Bool) -> String {
        var rows: [(id: Int, header: Bool, cells: [Int: Block])] = [], width = 0
        for b in cells {
            guard let row = b.path.first(where: { if case .tableRow = $0.kind { true } else { $0.kind == .tableHeaderRow } }) else { continue }
            var column = 0
            for c in b.path { if case .tableCell(let i) = c.kind { column = i } }
            for c in b.path { if case .table(let columns) = c.kind { width = columns.count } }
            if rows.last?.id != row.identity { rows.append((row.identity, row.kind == .tableHeaderRow, [:])) }
            rows[rows.count - 1].cells[column] = b
        }
        if chat {
            let text = rows.map { r in (0..<width).map { r.cells[$0]?.spans.map(\.text).joined() ?? "" } }
            return "<pre><code>" + escape(Table(rows: text).aligned) + "</code></pre>"
        }
        return "<table>" + rows.map { r in
            let tag = r.header ? "th" : "td"
            return "<tr>" + (0..<width).map { "<\(tag)>" + (r.cells[$0]?.spans.map { span($0, inCode: false) }.joined() ?? "") + "</\(tag)>" }.joined() + "</tr>"
        }.joined() + "</table>"
    }

    private static func span(_ s: Span, inCode: Bool) -> String {
        if s.breaks { return "<br>" }
        var h = escape(inCode && s.text.hasSuffix("\n") ? String(s.text.dropLast()) : s.text)
        if inCode { return h }
        if s.style.contains(.code) { h = "<code>\(h)</code>" }
        if s.style.contains(.strikethrough) { h = "<s>\(h)</s>" }
        if s.style.contains(.emphasized) { h = "<i>\(h)</i>" }
        if s.style.contains(.stronglyEmphasized) { h = "<b>\(h)</b>" }
        // Only web and mail addresses, so a paste cannot carry a script link.
        if let link = s.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") { h = "<a href=\"\(escape(link.absoluteString))\">\(h)</a>" }
        return h
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
