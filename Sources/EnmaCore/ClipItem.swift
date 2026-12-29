import CryptoKit
import Foundation

public enum ClipKind: String, Codable, Sendable {
    case text, code, link, color, image, pdf, file
}

/// Everything the ring needs to draw a card. The full content lives in `ClipPayload`.
public struct ClipItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var createdAt: Date
    public var kind: ClipKind
    public var title: String
    /// Text prefix for preview and search, capped so metadata stays small.
    public var text: String
    public var sourceName: String?
    public var sourceBundleID: String?
    public var pinned: Bool
    public var sensitive: Bool
    public var byteCount: Int
    public var fingerprint: String
    public var thumbnail: Data?
    public var filePaths: [String]
    /// Text read from a picture for search. Nil until read, empty when there was none.
    public var imageText: String?
    public var lastPastedAt: Date?
    public var lastPastedApp: String?
    /// The web page it was copied from, when the browser says.
    public var page: String?
    /// The code language, when the editor says.
    public var language: String?
    /// The file it was copied from, when the editor says.
    public var file: String?
    public var fileLine: Int?
    /// A password manager said so, or it came from one. Unlike a guess, nothing about it is shown until the user asks to see it.
    public var password: Bool?

    public init(id: UUID = UUID(), createdAt: Date = Date(), kind: ClipKind, title: String, text: String = "",
                sourceName: String? = nil, sourceBundleID: String? = nil, pinned: Bool = false,
                sensitive: Bool = false, byteCount: Int = 0, fingerprint: String = UUID().uuidString,
                thumbnail: Data? = nil, filePaths: [String] = []) {
        self.id = id; self.createdAt = createdAt; self.kind = kind; self.title = title; self.text = text
        self.sourceName = sourceName; self.sourceBundleID = sourceBundleID; self.pinned = pinned
        self.sensitive = sensitive; self.byteCount = byteCount; self.fingerprint = fingerprint
        self.thumbnail = thumbnail; self.filePaths = filePaths
    }

    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        // Searching must not reveal what a masked item contains.
        let haystack = sensitive ? (sourceName ?? "") : [title, text, imageText ?? "", sourceName ?? "", kind.rawValue].joined(separator: "\n")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Password managers empty the clipboard a little after a copy. If that happens to a short,
    /// recent, unpinned piece of text, it was almost certainly a password.
    public func shouldForgetAfterClear(now: Date = Date()) -> Bool {
        !pinned && [.text, .code].contains(kind) && text.count <= 128 && !text.contains(where: \.isNewline)
            && now.timeIntervalSince(createdAt) < 300
    }
}

/// Raw pasteboard contents: one dictionary (type to data) per pasteboard item.
public struct ClipPayload: Codable, Equatable, Sendable {
    public var items: [[String: Data]]
    public init(items: [[String: Data]]) { self.items = items }

    public var byteCount: Int { items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } } }
    public func first(_ type: String) -> Data? { items.lazy.compactMap { $0[type] }.first }
    public var string: String? { first(PasteType.text).flatMap { String(data: $0, encoding: .utf8) } }

    public var fingerprint: String {
        var hash = SHA256()
        // Apps attach varying rich formats to the same text, so plain text decides identity.
        if let string, first(PasteType.fileURL) == nil, first(PasteType.png) == nil {
            hash.update(data: Data(string.utf8))
        } else {
            for item in items {
                for key in item.keys.sorted() {
                    hash.update(data: Data(key.utf8))
                    hash.update(data: item[key]!)
                }
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum PasteType {
    public static let text = "public.utf8-plain-text"
    public static let rtf = "public.rtf"
    public static let html = "public.html"
    public static let png = "public.png"
    public static let tiff = "public.tiff"
    public static let pdf = "com.adobe.pdf"
    public static let url = "public.url"
    public static let fileURL = "public.file-url"
    /// Photos from a phone come as one of these alone. They are kept as PNG, like every other picture.
    public static let photos = ["public.jpeg", "public.heic"]
    public static let captured = [text, rtf, html, png, tiff] + photos + [pdf, url, fileURL]
    /// Set by macOS on a copy that came from another device of the same Apple Account.
    public static let remote = "com.apple.is-remote-clipboard"

    /// Markers from nspasteboard.org. These say that nobody chose to copy this, for example a text expander at work.
    public static let passing: Set<String> = ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
    /// And these that it is a password.
    public static let concealed = "org.nspasteboard.ConcealedType"
    public static let passwordMarkers: Set<String> = [concealed, "com.agilebits.onepassword"]
}
