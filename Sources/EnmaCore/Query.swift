import Foundation
import UniformTypeIdentifiers

/// Ring search: plain words plus "type:image", "app:figma", "date:today" and "is:pinned".
public struct Query: Equatable {
    public static let types = ["text", "link", "code", "image", "file", "folder", "pdf", "video", "color"]
    public private(set) var words: [String] = []
    public private(set) var type: String?
    public private(set) var app: String?
    public private(set) var date: String?
    public private(set) var pinned = false

    public init(_ raw: String) {
        for part in raw.split(whereSeparator: \.isWhitespace).map(String.init) {
            let pair = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.lowercased() }
            guard pair.count == 2 else { words.append(part); continue }
            switch pair[0] {
            // An unfinished filter matches everything, so the list does not flash empty while typing.
            case "type": type = Self.types.first { !pair[1].isEmpty && $0.hasPrefix(pair[1]) } ?? (pair[1].isEmpty ? nil : pair[1])
            case "app": app = pair[1].isEmpty ? nil : pair[1]
            case "date": date = pair[1].isEmpty ? nil : pair[1]
            case "is": pinned = "pinned".hasPrefix(pair[1]) && !pair[1].isEmpty
            default: words.append(part)
            }
        }
    }

    public func matches(_ i: ClipItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if pinned, !i.pinned { return false }
        if let app, i.sourceName?.range(of: app, options: [.caseInsensitive, .diacriticInsensitive]) == nil { return false }
        if let type, !Self.types(of: i).contains(type) { return false }
        if let date {
            let day = { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now))! }
            let range: (Date, Date)? = switch date {
            case _ where "today".hasPrefix(date): (day(0), .distantFuture)
            case _ where "yesterday".hasPrefix(date): (day(1), day(0))
            case _ where "week".hasPrefix(date): (day(6), .distantFuture)
            case _ where "month".hasPrefix(date): (day(29), .distantFuture)
            default: nil
            }
            guard let range, i.createdAt >= range.0, i.createdAt < range.1 else { return false }
        }
        return words.isEmpty || i.matches(words.joined(separator: " "))
    }

    /// Adds, advances or removes the type filter, keeping whatever else was typed.
    public static func cyclingType(in raw: String) -> String {
        let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        let rest = parts.filter { !$0.lowercased().hasPrefix("type:") }
        let next: String? = if let now = Query(raw).type, let i = types.firstIndex(of: now) { i + 1 < types.count ? types[i + 1] : nil } else { types[0] }
        return ((next.map { ["type:\($0)"] } ?? []) + rest).joined(separator: " ") + (next != nil && rest.isEmpty ? " " : "")
    }

    static func types(of i: ClipItem) -> Set<String> {
        var out: Set<String> = [i.kind.rawValue]
        guard i.kind == .file else { return out }
        for path in i.filePaths {
            let ext = (path as NSString).pathExtension.lowercased()
            if ext.isEmpty { out.insert("folder"); continue }
            if ext == "ts" { out.insert("code"); continue }
            guard let t = UTType(filenameExtension: ext) else { continue }
            if t.conforms(to: .image) { out.insert("image") }
            if t.conforms(to: .pdf) { out.insert("pdf") }
            if t.conforms(to: .movie) { out.insert("video") }
            if t.conforms(to: .sourceCode) || t.conforms(to: .json) || t.conforms(to: .script) { out.insert("code") }
        }
        return out
    }
}
