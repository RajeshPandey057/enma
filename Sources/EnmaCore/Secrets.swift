import Foundation

/// Finds keys and passwords inside longer text. Only shapes that are hardly ever anything else, so a warning can be trusted.
public enum Secrets {
    /// Name, pattern, and which group holds the secret itself.
    private static let shapes: [(String, NSRegularExpression, Int)] = [
        ("private key", #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)"#, 0),
        ("AWS key", #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#, 0),
        ("GitHub token", #"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,})\b"#, 0),
        ("GitLab token", #"\bglpat-[A-Za-z0-9_-]{20,}"#, 0),
        ("API key", #"\bsk-[A-Za-z0-9_-]{20,}"#, 0),
        ("Stripe key", #"\b[rs]k_live_[A-Za-z0-9]{16,}\b"#, 0),
        ("Slack token", #"\bxox[abposr]-[A-Za-z0-9-]{10,}"#, 0),
        ("Slack webhook", #"https://hooks\.slack\.com/services/[A-Za-z0-9/]{20,}"#, 0),
        ("Google key", #"\bAIza[A-Za-z0-9_-]{35}"#, 0),
        ("npm token", #"\bnpm_[A-Za-z0-9]{36}\b"#, 0),
        ("login token", #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#, 0),
        ("password in a link", #"\b[a-z][a-z0-9+.-]*://[^\s:/@]+:([^\s/@]{3,})@"#, 1),
        // Settings files: a name that says it is secret, then a value long enough to be one. References such as $TOKEN are not values.
        ("secret setting", #"(?im)^\s*(?:export\s+)?["']?[\w.-]*(?:secret|token|password|passwd|api[_-]?key|private[_-]?key)["']?\s*[:=]\s*["']?(?![$<{%]|process\.|os\.|env[.(])([^\s"',;()]{8,})"#, 1),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1), $0.2) }

    private static func found(_ s: String) -> [(name: String, range: NSRange)] {
        let all = NSRange(location: 0, length: (s as NSString).length)
        var out: [(name: String, range: NSRange)] = []
        for (name, re, group) in shapes {
            for m in re.matches(in: s, range: all) where !out.contains(where: { NSIntersectionRange($0.range, m.range(at: group)).length > 0 }) { out.append((name, m.range(at: group))) }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// The kinds of secret present, once each.
    public static func kinds(in s: String) -> [String] { found(s).reduce(into: []) { if !$0.contains($1.name) { $0.append($1.name) } } }

    /// The kinds that should be left out of a paste. None when the text is nothing but the key, because then the key is what was wanted.
    public static func inside(_ s: String) -> [String] {
        let all = found(s)
        if all.count == 1, (s as NSString).substring(with: all[0].range) == s.trimmed { return [] }
        return kinds(in: s)
    }

    public static func hidden(_ s: String) -> String {
        let out = NSMutableString(string: s)
        for f in found(s).reversed() { out.replaceCharacters(in: f.range, with: "[\(f.name) removed]") }
        return out as String
    }
}
