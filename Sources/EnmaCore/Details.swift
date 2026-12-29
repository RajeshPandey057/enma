import Foundation

public struct Field: Equatable, Sendable {
    public let name: String, value: String
    public init(_ name: String, _ value: String) { self.name = name; self.value = value }
}

public enum Details {
    public static func fields(texts: [String]) -> [Field] {
        if let n = Numbers.values(in: texts) {
            let sum = n.reduce(0, +)
            return [Field("Total", Numbers.format(sum)), Field("Average", Numbers.format(sum / Decimal(n.count))),
                    Field("Smallest", Numbers.format(n.min()!)), Field("Largest", Numbers.format(n.max()!)), Field("Count", "\(n.count)")]
        }
        // Detection runs on every opening, so very long text is only sampled.
        let text = String(texts.joined(separator: "\n").prefix(20_000))
        var out: [Field] = []
        func add(_ name: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty, !out.contains(where: { $0.value == v }), out.count < 30 { out.append(Field(name, v)) }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Classifier.isLink(trimmed), let c = URLComponents(string: trimmed) {
            add("Host", c.host ?? ""); add("Path", c.path == "/" ? "" : c.path)
            for q in c.queryItems ?? [] { add(q.name, q.value ?? "") }
            return out
        }
        for m in matches(#"(?m)^[ \t]*([A-Za-z][A-Za-z0-9 /#._-]{1,28}):[ \t]+(\S[^\n]*)$"#, text) { add(m[1], m[2]) }
        for m in matches(#"(?:[$€£₹¥]|\b(?:USD|EUR|GBP|INR|Rs\.?)\s?)\s?\d[\d,]*(?:\.\d+)?"#, text) { add("Amount", m[0]) }
        for m in matches(#"\b[A-Z]{2,6}-\d{2,}[A-Z0-9-]*\b"#, text) { add("Reference", m[0]) }
        let kinds: NSTextCheckingResult.CheckingType = [.date, .link, .phoneNumber, .address]
        if let detector = try? NSDataDetector(types: kinds.rawValue) {
            let ns = text as NSString
            detector.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                guard let m else { return }
                let value = ns.substring(with: m.range)
                switch m.resultType {
                case .date: add("Date", value)
                case .link: add(m.url?.scheme == "mailto" ? "Email" : "Link", value)
                case .phoneNumber: add("Phone", value)
                case .address: add("Address", value)
                default: break
                }
            }
        }
        add("Words", "\(text.split(whereSeparator: \.isWhitespace).count)")
        if !out.contains(where: { $0.name == "Characters" }) { out.append(Field("Characters", "\(text.count)")) }
        return out
    }

    static func matches(_ pattern: String, _ s: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }
}
