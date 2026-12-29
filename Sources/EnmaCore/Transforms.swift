import AppKit
import Vision

public struct TextTool: Sendable {
    public let title: String
    public let apply: @Sendable (String) -> String
}

public enum Transforms {
    /// Only tools that would change this text or make sense for it.
    public static func tools(for text: String) -> [TextTool] {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [TextTool] = []
        func add(_ title: String, _ f: @escaping @Sendable (String) -> String) { out.append(TextTool(title: title, apply: f)) }

        if let c = Classifier.rgb(from: s) {
            for f in colors(c) { let v = f.value; add(f.name) { _ in v } }
            return out
        }
        if Classifier.isLink(s) {
            if cleanLink(s) != s { add("Remove tracking") { cleanLink($0) } }
            add("Markdown link") { "[\(URLComponents(string: $0.trimmed)?.host ?? "link")](\($0.trimmed))" }
            add("Decode") { $0.removingPercentEncoding ?? $0 }
            return out
        }
        out += encoders(for: s)
        if json(s, pretty: true) != nil {
            add("Format JSON") { json($0, pretty: true) ?? $0 }
            add("Compact JSON") { json($0, pretty: false) ?? $0 }
        }
        if Table.parse(text) != nil {
            if !text.contains("\t") { add("Table for spreadsheets") { Table.parse($0)?.tabSeparated ?? $0 } }
            add("Markdown table") { Table.parse($0)?.markdown ?? $0 }
        }
        if TextFormat.of(text) == .markdown { add("Without Markdown marks") { Markdown.plain($0) } }
        let letters = s.contains(where: \.isLetter)
        if letters {
            add("UPPERCASE") { $0.uppercased() }
            add("lowercase") { $0.lowercased() }
            add("Title Case") { titleCase($0) }
            add("Sentence case") { sentenceCase($0) }
        }
        if letters, s.count <= 200, !s.contains(where: \.isNewline) {
            add("camelCase") { let w = words($0); return (w.first ?? "") + w.dropFirst().map(\.capitalized).joined() }
            add("snake_case") { words($0).joined(separator: "_") }
            add("kebab-case") { words($0).joined(separator: "-") }
        }
        if s.contains(where: \.isNewline) {
            add("One line") { $0.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }.joined(separator: " ") }
            add("Sort lines") { $0.components(separatedBy: "\n").sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n") }
            add("Remove duplicate lines") { var seen = Set<String>(); return $0.components(separatedBy: "\n").filter { seen.insert($0).inserted }.joined(separator: "\n") }
        }
        if s != text { add("Trim spaces") { $0.trimmed } }
        return s.isEmpty ? out : out + encodings
    }

    static func titleCase(_ s: String) -> String {
        s.replacing(#"\p{L}[\p{L}\p{M}\p{N}'’]*"#) { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
    }
    static func sentenceCase(_ s: String) -> String {
        s.lowercased().replacing(#"(?:^|[.!?]\s+|\n\s*)\p{L}"#) { $0.uppercased() }
    }
    static func words(_ s: String) -> [String] {
        s.replacing(#"[\p{Ll}\p{N}]\p{Lu}"#) { "\($0.first!) \($0.last!)" }
            .split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
    }

    static func json(_ s: String, pretty: Bool) -> String? {
        let t = s.trimmed
        guard t.hasPrefix("{") || t.hasPrefix("["), (try? JSONSerialization.jsonObject(with: Data(t.utf8))) != nil else { return nil }
        // Re-spaced rather than re-encoded, so key order and number precision are untouched.
        var out = "", depth = 0, inString = false, escaped = false
        func line() { if pretty { out += "\n" + String(repeating: "  ", count: depth) } }
        let c = Array(t)
        for (i, ch) in c.enumerated() {
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true; out.append(ch)
            case "{", "[":
                out.append(ch); depth += 1
                if let next = c[(i + 1)...].first(where: { !$0.isWhitespace }), next != "}", next != "]" { line() }
            case "}", "]":
                depth -= 1
                if let last = c[..<i].last(where: { !$0.isWhitespace }), last != "{", last != "[" { line() }
                out.append(ch)
            case ",": out.append(ch); line()
            case ":": out += pretty ? ": " : ":"
            default: if !ch.isWhitespace { out.append(ch) }
            }
        }
        return out
    }

    static func cleanLink(_ s: String) -> String {
        guard var c = URLComponents(string: s.trimmed), let items = c.percentEncodedQueryItems else { return s }
        let junk: Set<String> = ["fbclid", "gclid", "dclid", "msclkid", "igshid", "mc_cid", "mc_eid", "si", "_hsenc", "_hsmi"]
        let kept = items.filter { !junk.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
        guard kept.count != items.count else { return s }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.string ?? s
    }

    static func colors(_ c: (r: Double, g: Double, b: Double, a: Double)) -> [Field] {
        let v = [c.r, c.g, c.b].map { Int(($0 * 255).rounded()) }
        let hi = max(c.r, c.g, c.b), lo = min(c.r, c.g, c.b), d = hi - lo, l = (hi + lo) / 2
        var h = 0.0
        if d > 0 {
            if hi == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) } else if hi == c.g { h = (c.b - c.r) / d + 2 } else { h = (c.r - c.g) / d + 4 }
            h = h * 60; if h < 0 { h += 360 }
        }
        let s = d == 0 ? 0 : d / (1 - abs(2 * l - 1))
        let alpha = String(format: "%.2f", c.a), hasAlpha = c.a < 1
        let rgb = v.map(String.init).joined(separator: ", ")
        let hsl = "\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%"
        return [Field("RGB", hasAlpha ? "rgba(\(rgb), \(alpha))" : "rgb(\(rgb))"),
                Field("HSL", hasAlpha ? "hsla(\(hsl), \(alpha))" : "hsl(\(hsl))"),
                Field("HEX", "#" + v.map { String(format: "%02X", $0) }.joined() + (hasAlpha ? String(format: "%02X", Int((c.a * 255).rounded())) : "")),
                Field("SwiftUI", String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", c.r, c.g, c.b) + (hasAlpha ? ".opacity(\(alpha))" : ""))]
    }

    /// Runs on this Mac through Vision. Blocking, so call it off the main thread.
    public static func recognizeText(in image: Data) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        guard (try? VNImageRequestHandler(data: image).perform([request])) != nil else { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func replacing(_ pattern: String, _ f: (String) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return self }
        let out = NSMutableString(string: self)
        for m in re.matches(in: self, range: NSRange(location: 0, length: out.length)).reversed() {
            out.replaceCharacters(in: m.range, with: f(out.substring(with: m.range)))
        }
        return out as String
    }
}
