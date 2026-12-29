import Foundation

/// A ready-made command for the "|" window.
public struct Recipe: Equatable, Identifiable, Sendable {
    public enum Need: String, CaseIterable, Sendable { case any, lines, links, json, yaml, csv, xml, html, markdown, url, python, javascript, shell, certificate, domain, files, image, media, pdf, document }
    public let title: String, command: String, tool: String
    /// Homebrew's name for it. Nil when it comes with macOS.
    public let brew: String?
    public let needs: Set<Need>, network: Bool
    public var id: String { command }
    public init(_ title: String, _ command: String, _ tool: String, brew: String? = nil, _ needs: Set<Need>, network: Bool = false) {
        self.title = title; self.command = command; self.tool = tool; self.brew = brew; self.needs = needs; self.network = network
    }

    /// What a copied item can be used as.
    public static func needs(of text: String, language: String? = nil, paths: [String]) -> Set<Need> {
        if !paths.isEmpty {
            var out: Set<Need> = [.files]
            func all(_ types: Set<String>) -> Bool { paths.allSatisfy { types.contains(($0 as NSString).pathExtension.lowercased()) } }
            if all(["png", "jpg", "jpeg", "heic", "gif", "tiff", "tif", "webp", "bmp"]) { out.insert(.image) }
            if all(["mov", "mp4", "m4v", "mkv", "webm", "avi", "mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg"]) { out.insert(.media) }
            if all(["pdf"]) { out.insert(.pdf) }
            if all(["doc", "docx", "rtf", "rtfd", "odt", "html", "htm", "webarchive"]) { out.insert(.document) }
            return out
        }
        let s = text.trimmed
        func has(_ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
        var out: Set<Need> = [.any]
        if s.contains(where: \.isNewline) { out.insert(.lines) }
        switch TextFormat.of(text) {
        case .json: out.insert(.json)
        case .csv: out.insert(.csv)
        case .code:
            switch language?.lowercased() {
            case "python": out.insert(.python)
            case "javascript", "typescript", "javascriptreact", "typescriptreact": out.insert(.javascript)
            case "shellscript", "sh", "bash", "zsh": out.insert(.shell)
            case .some: break
            case nil:
                if has(#"^#!.*\b(?:ba|z)?sh\b"#) { out.insert(.shell) } else if has(#"(?m)^(?:def \w+\(.*\).*:|from [\w.]+ import |import \w+$|class \w+.*:)\s*"#) { out.insert(.python) }
                else if has(#"(?m)^\s*(?:export |import .* from |const \w+ ?=|(?:async )?function \w*\()"#) { out.insert(.javascript) }
            }
        case .markdown: out.insert(.markdown)
        case .link: out.insert(.url)
        default: break
        }
        if has(#"^<(?:!DOCTYPE html|html|head|body|div|p|a|ul|ol|table|span|h[1-6]|section|article)\b"#) { out.insert(.html) } else if has(#"^<(?:\?xml|!DOCTYPE|[A-Za-z][\w:.-]*[\s/>])"#) { out.insert(.xml) }
        if !out.contains(.json), !out.contains(.xml), !out.contains(.html), has(#"^(?:---\s*\n)?(?:#[^\n]*\n)*[\w."-]+:(?: [^\n]+)?\n(?:[ \t]*(?:- |[\w."-]+:|#)[^\n]*\n?)+$"#) { out.insert(.yaml) }
        if has("-----BEGIN CERTIFICATE-----") { out.insert(.certificate) }
        if !out.contains(.url), Links.all(in: text).count > 0 { out.insert(.links) }
        if has(#"^(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,}$"#) { out.insert(.domain) }
        return out
    }

    /// The ones made for this kind of item, then the general ones. Those that need an install come last.
    public static func suited(to needs: Set<Need>, installed: Set<String>, from all: [Recipe] = all) -> [Recipe] {
        func rank(_ r: Recipe) -> Int { (r.brew != nil && !installed.contains(r.tool) ? 4 : 0) + (r.needs.isDisjoint(with: needs.subtracting([.any, .lines, .files])) ? r.needs.contains(.any) ? 2 : 1 : 0) }
        return all.enumerated().filter { !$0.element.needs.isDisjoint(with: needs) }.sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}
