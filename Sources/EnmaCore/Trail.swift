import Foundation

/// The history as a story: what was copied, when and from where, split wherever there was a long pause.
public enum Trail {
    public static let pause: TimeInterval = 30 * 60

    /// Newest stretch first, oldest copy first inside each. Hidden items are left out.
    public static func stretches(_ items: [ClipItem]) -> [[ClipItem]] {
        var out: [[ClipItem]] = []
        for i in items.filter({ !$0.sensitive }).sorted(by: { $0.createdAt < $1.createdAt }) {
            if let last = out.last?.last, i.createdAt.timeIntervalSince(last.createdAt) < pause { out[out.count - 1].append(i) } else { out.append([i]) }
        }
        return out.reversed()
    }

    public static func place(_ i: ClipItem) -> String? {
        if let f = i.file { return (f as NSString).lastPathComponent + (i.fileLine.map { ":\($0)" } ?? "") }
        return i.page.flatMap { URL(string: $0)?.host } ?? i.sourceName
    }

    public static func markdown(_ items: [ClipItem]) -> String {
        stretches(items).map { part in
            let day = part[0].createdAt.formatted(date: .abbreviated, time: .omitted)
            return "## \(day), \(part[0].createdAt.formatted(date: .omitted, time: .shortened)) to \(part[part.count - 1].createdAt.formatted(date: .omitted, time: .shortened))\n\n" + part.map { i in
                let title = Secrets.hidden(i.title).replacingOccurrences(of: "\n", with: " "), link = i.page ?? (i.kind == .link ? i.text.trimmed : nil)
                return "- \(i.createdAt.formatted(date: .omitted, time: .shortened)) \(i.kind == .code ? "`\(title.replacingOccurrences(of: "`", with: "'"))`" : title)"
                    + (place(i).map { " (\($0))" } ?? "") + (link.map { $0 == title ? "" : " <\($0)>" } ?? "")
            }.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }
}

/// Several items as one message for an AI chat, each with its origin, with keys and passwords taken out.
public enum ContextPack {
    public struct Part {
        public let item: ClipItem, body: String
        /// The name of the file the body came from, if it did.
        public let file: String?
        public init(item: ClipItem, body: String, file: String? = nil) { self.item = item; self.body = body; self.file = file }
    }
    public static func text(_ parts: [Part]) -> String {
        parts.enumerated().map { n, p in
            let i = p.item, from = p.file ?? i.file.map { $0 + (i.fileLine.map { ":\($0)" } ?? "") } ?? i.page ?? i.sourceName
            let what = switch i.kind { case .code: "Code"; case .link: "Link"; case .file: "File"; case .image: "Picture"; case .pdf: "PDF"; case .color: "Colour"; case .text: "Text" }
            let body = Secrets.hidden(p.body)
            let language = i.language ?? p.file.map { ($0 as NSString).pathExtension }
            let fenced = i.kind == .code || p.file != nil || (body.contains("\n") && TextFormat.of(body) != .markdown)
            return "### \(n + 1). \(what)\(from.map { " from \($0)" } ?? "")\n\n" + (body.isEmpty ? "(attached)" : fenced ? Fence.block(body, language: language) : body)
        }.joined(separator: "\n\n") + "\n"
    }
}
