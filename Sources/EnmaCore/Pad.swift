import Foundation

/// The scratchpad's text rules, with no UI so they can be tested directly.
public enum Pad {
    public struct Edit: Equatable {
        public let range: NSRange, text: String
        /// Where the cursor goes afterwards.
        public let cursor: Int
        public init(range: NSRange, text: String, cursor: Int) { self.range = range; self.text = text; self.cursor = cursor }
    }
    private static let marker = try! NSRegularExpression(pattern: #"^([ \t]*)(?:([-*+]) (\[[ xX]\] )?|(\d{1,4})([.)]) )"#)

    private static func line(_ s: NSString, _ at: Int) -> NSRange {
        var r = s.lineRange(for: NSRange(location: at, length: 0))
        while r.length > 0, let u = UnicodeScalar(s.character(at: NSMaxRange(r) - 1)), CharacterSet.newlines.contains(u) { r.length -= 1 }
        return r
    }

    /// Return inside a list starts the next item. On an empty item it ends the list. Nil means a normal return.
    public static func newline(_ text: String, at cursor: Int) -> Edit? {
        let s = text as NSString, l = line(s, cursor), body = s.substring(with: l)
        guard let m = marker.firstMatch(in: body, range: NSRange(location: 0, length: l.length)), cursor >= l.location + m.range.length else { return nil }
        func part(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : (body as NSString).substring(with: m.range(at: i)) }
        if (body as NSString).substring(from: m.range.length).trimmed.isEmpty { return Edit(range: l, text: "", cursor: l.location) }
        let next = part(2).isEmpty ? "\(part(1))\((Int(part(4)) ?? 0) + 1)\(part(5)) " : "\(part(1))\(part(2)) \(part(3).isEmpty ? "" : "[ ] ")"
        return Edit(range: NSRange(location: cursor, length: 0), text: "\n" + next, cursor: cursor + 1 + (next as NSString).length)
    }

    /// Ticks or unticks the checkbox on the line, or adds one.
    public static func toggleCheck(_ text: String, at cursor: Int) -> Edit {
        let s = text as NSString, l = line(s, cursor), body = s.substring(with: l)
        let new: String
        if let r = body.range(of: #"^\s*[-*+] \[[ xX]\]"#, options: .regularExpression) {
            let head = String(body[r])
            new = head.dropLast(3) + (head.hasSuffix("[ ]") ? "[x]" : "[ ]") + body[r.upperBound...]
        } else if let r = body.range(of: #"^\s*[-*+] "#, options: .regularExpression) { new = body[r] + "[ ] " + body[r.upperBound...]
        } else {
            let indent = body.prefix { $0 == " " || $0 == "\t" }
            new = indent + "- [ ] " + body.dropFirst(indent.count)
        }
        return Edit(range: l, text: new, cursor: max(l.location, cursor + (new as NSString).length - l.length))
    }

    /// Nil when the line is not a list item, so Tab keeps its usual meaning.
    public static func indent(_ text: String, at cursor: Int, out: Bool) -> Edit? {
        let s = text as NSString, l = line(s, cursor), body = s.substring(with: l)
        guard marker.firstMatch(in: body, range: NSRange(location: 0, length: l.length)) != nil else { return nil }
        let new = out ? String(body.dropFirst(min(2, body.prefix { $0 == " " }.count))) : "  " + body
        return Edit(range: l, text: new, cursor: max(l.location, cursor + (new as NSString).length - l.length))
    }

    /// The answer when the text before the cursor on this line is a sum ending in "=".
    public static func answer(_ text: String, at cursor: Int) -> String? {
        let s = text as NSString, l = line(s, cursor)
        guard cursor == NSMaxRange(l) else { return nil }
        let body = s.substring(with: l).trimmed
        guard body.hasSuffix("="), body.count > 1 else { return nil }
        // "Tent: 12 × 4 =" counts too.
        let sum = body.replacingOccurrences(of: #"^(?:[-*+] (?:\[[ xX]\] )?)?(?:[^:=]*[a-zA-Z][^:=]*:\s*)?"#, with: "", options: .regularExpression)
        return Calc.answer(sum, strict: false)
    }

    /// The pad with something added below, one blank line apart.
    public static func appending(_ entry: String, to text: String) -> String {
        let old = text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        return (old.isEmpty ? "" : old + "\n\n") + entry.trimmingCharacters(in: .newlines) + "\n"
    }
}

/// Code as Markdown.
public enum Fence {
    public static func block(_ code: String, language: String? = nil) -> String {
        // The fence must be longer than any inside the code.
        let longest = Details.matches("`{3,}", code).map { $0[0].count }.max() ?? 2
        let mark = String(repeating: "`", count: max(3, longest + 1))
        return "\(mark)\(language.map(name) ?? "")\n\(code.trimmingCharacters(in: .newlines))\n\(mark)"
    }
    /// VS Code's names, where Markdown uses another.
    private static func name(_ s: String) -> String { ["typescriptreact": "tsx", "javascriptreact": "jsx", "shellscript": "sh", "csharp": "cs", "plaintext": "", "objective-c": "objc"][s] ?? s }

    public static func fileExtension(_ language: String?) -> String {
        guard let l = language else { return "txt" }
        return ["typescript": "ts", "javascript": "js", "typescriptreact": "tsx", "javascriptreact": "jsx", "python": "py", "ruby": "rb", "rust": "rs", "shellscript": "sh", "markdown": "md", "csharp": "cs",
                "kotlin": "kt", "plaintext": "txt", "jsonc": "json", "dockerfile": "dockerfile", "makefile": "mk", "objective-c": "m"][l]
            ?? (l.range(of: #"^[a-z0-9]{1,10}$"#, options: .regularExpression) != nil ? l : "txt")
    }
}
