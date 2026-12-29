import Foundation

public enum Links {
    /// Every web link in a text, in order, once each. Bare domains count only with "www." or a path, so "config.json" is not a link.
    public static func all(in text: String) -> [URL] {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let s = String(text.prefix(500_000)) as NSString
        var seen = Set<String>(), out: [URL] = []
        d.enumerateMatches(in: s as String, range: NSRange(location: 0, length: s.length)) { m, _, _ in
            guard let m, var url = m.url, ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return }
            let written = s.substring(with: m.range)
            // The system finder keeps the closing bracket of "(see https://…)".
            if url.absoluteString.hasSuffix(")"), url.absoluteString.filter({ $0 == ")" }).count > url.absoluteString.filter({ $0 == "(" }).count {
                url = URL(string: String(url.absoluteString.dropLast())) ?? url
            }
            if written.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) == nil {
                guard written.lowercased().hasPrefix("www.") || written.contains("/") else { return }
                url = URL(string: "https://" + written) ?? url
            }
            if seen.insert(url.absoluteString).inserted { out.append(url) }
        }
        return out
    }
}
