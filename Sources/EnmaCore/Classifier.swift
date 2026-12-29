import Foundation

public enum Classifier {
    public static func kind(of raw: String) -> ClipKind {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if rgb(from: s) != nil { return .color }
        if isLink(s) { return .link }
        return looksLikeCode(s) ? .code : .text
    }

    public static func isLink(_ s: String) -> Bool {
        guard !s.isEmpty, s.count < 4096, !s.contains(where: \.isWhitespace),
              let c = URLComponents(string: s), let scheme = c.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && !(c.host ?? "").isEmpty
    }

    /// Accepts #RGB, #RRGGBB and #RRGGBBAA. Components are 0...1.
    public static func rgb(from s: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        guard s.hasPrefix("#") else { return nil }
        var hex = String(s.dropFirst())
        guard hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        if hex.count == 6 { hex += "FF" }
        guard hex.count == 8, let v = UInt32(hex, radix: 16) else { return nil }
        func part(_ shift: UInt32) -> Double { Double((v >> shift) & 0xFF) / 255 }
        return (part(24), part(16), part(8), part(0))
    }

    static func looksLikeCode(_ s: String) -> Bool {
        let sample = String(s.prefix(4000))
        let lines = sample.split(separator: "\n")
        var score = 0
        let words = #"(?m)^\s*(func|def|class|struct|enum|import|from|const|let|var|return|public|private|static|async|if|for|while|SELECT|INSERT|UPDATE|#include|package|fn|export|function)\b"#
        if sample.range(of: words, options: .regularExpression) != nil { score += 1 }
        if sample.range(of: #"[{};]\s*(\n|$)"#, options: .regularExpression) != nil { score += 1 }
        if sample.range(of: #"(=>|->|==|!=|&&|\|\||::|</[a-zA-Z]+>|\w+\([^)]*\)\s*[{;:])"#, options: .regularExpression) != nil { score += 1 }
        if lines.count > 1, lines.contains(where: { $0.hasPrefix("  ") || $0.hasPrefix("\t") }) { score += 1 }
        return score >= 2
    }

    /// Many sites and terminals copy secrets without a privacy marker, so guess from the shape.
    /// A false positive only masks the card and shortens its life.
    public static func looksSensitive(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("otpauth://") || s.contains("PRIVATE KEY-----") { return true }
        guard !s.contains(where: \.isWhitespace), !isLink(s), rgb(from: s) == nil else { return false }
        if s.range(of: #"^\d{6}$"#, options: .regularExpression) != nil { return true }
        let prefixes = ["sk-", "sk_live_", "ghp_", "gho_", "github_pat_", "xoxb-", "xoxp-", "AKIA", "eyJ"]
        if s.count >= 16, prefixes.contains(where: s.hasPrefix) { return true }
        guard (8...64).contains(s.count), s.contains(where: \.isNumber) else { return false }
        // Emails, paths, file names and calls are the common look-alikes.
        if s.range(of: #"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil { return false }
        if s.contains("/") || s.contains("(") || s.range(of: #"\.[A-Za-z]{1,5}$"#, options: .regularExpression) != nil { return false }
        let upper = s.contains(where: \.isUppercase), lower = s.contains(where: \.isLowercase)
        let symbol = s.contains { !$0.isLetter && !$0.isNumber && !"-_.".contains($0) }
        if upper && lower && symbol { return true }
        // Generated Apple-style passwords: groups of six joined by hyphens.
        if s.range(of: #"^[A-Za-z0-9]{6}(-[A-Za-z0-9]{6}){2}$"#, options: .regularExpression) != nil { return true }
        // Base32 two-factor setup keys.
        return s.range(of: #"^[A-Z2-7]{16,64}$"#, options: .regularExpression) != nil
    }
}
