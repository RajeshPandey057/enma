import Foundation

public struct Snippet: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var text: String
    public init(id: UUID = UUID(), name: String, text: String) { self.id = id; self.name = name; self.text = text }

    /// Fills in {date}, {time} and {clipboard}.
    public func expanded(now: Date = Date(), clipboard: String?) -> String {
        // The clipboard goes last so braces inside it are left alone.
        text.replacingOccurrences(of: "{date}", with: now.formatted(date: .abbreviated, time: .omitted))
            .replacingOccurrences(of: "{time}", with: now.formatted(date: .omitted, time: .shortened))
            .replacingOccurrences(of: "{clipboard}", with: clipboard ?? "")
    }
}

/// All snippets in one encrypted file.
public final class SnippetFile {
    private let url: URL, vault: Vault
    public init(directory: URL, vault: Vault) { url = directory.appendingPathComponent("snippets.box"); self.vault = vault }

    public func load() -> [Snippet] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let plain = try? vault.open(data, name: url.lastPathComponent), let all = try? JSONDecoder().decode([Snippet].self, from: plain) { return all }
        // Moved aside so the next save cannot destroy something that might still be recoverable.
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
        return []
    }
    public func save(_ all: [Snippet]) throws {
        try vault.seal(JSONEncoder().encode(all), name: url.lastPathComponent).write(to: url, options: .atomic)
    }
}
