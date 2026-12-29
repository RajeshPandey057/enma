import Foundation

public struct Retention: Equatable {
    public var maxItems: Int
    public var maxAge: TimeInterval?
    /// Counted from the last copy or paste, so a password used all day stays.
    public var sensitiveAge: TimeInterval?
    /// For all items together, without the pinned ones.
    public var maxBytes: Int
    public init(maxItems: Int = 500, maxAge: TimeInterval? = nil, sensitiveAge: TimeInterval? = 12 * 3600, maxBytes: Int = 500 << 20) {
        self.maxBytes = maxBytes; self.maxItems = maxItems; self.maxAge = maxAge; self.sensitiveAge = sensitiveAge
    }
}

/// Encrypted history. Each item has a small `.meta` file and a `.data` file read only on demand.
/// Use from the main thread; disk writes run on a private serial queue.
public final class HistoryStore {
    public private(set) var items: [ClipItem] = []
    public var onChange: (() -> Void)?
    public var onWriteError: ((Error) -> Void)?

    private let directory: URL
    private let vault: Vault
    private var deleted: [(item: ClipItem, at: Date)] = []
    private let queue = DispatchQueue(label: "enma.store", qos: .utility)

    public init(directory: URL, vault: Vault) throws {
        self.directory = directory
        self.vault = vault
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        // Deletions waiting for a possible undo do not survive a restart.
        for url in files where url.pathExtension == "deleted" {
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("data"))
            try? FileManager.default.removeItem(at: url)
        }
        items = files.filter { $0.pathExtension == "meta" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let plain = try? vault.open(data, name: url.lastPathComponent) else { return nil }
            return try? JSONDecoder().decode(ClipItem.self, from: plain)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Newest copy first so a quick trigger pastes it, then pins, then the rest.
    public var ringOrder: [ClipItem] {
        guard let newest = items.first else { return [] }
        let rest = items.dropFirst()
        return [newest] + rest.filter(\.pinned) + rest.filter { !$0.pinned }
    }

    public func add(_ new: ClipItem, payload: ClipPayload) {
        if let i = items.firstIndex(where: { $0.fingerprint == new.fingerprint }) {
            var old = items.remove(at: i)
            old.createdAt = new.createdAt
            old.sourceName = new.sourceName
            old.sourceBundleID = new.sourceBundleID
            old.page = new.page
            old.language = new.language
            old.file = new.file
            old.fileLine = new.fileLine
            if new.sensitive { old.sensitive = true }
            if new.password == true { old.password = true }
            items.insert(old, at: 0)
            writeMeta(old)
        } else {
            items.insert(new, at: 0)
            // Payload first: a meta file must never point at missing data.
            write(name: "\(new.id).data") { try PropertyListEncoder.binary.encode(payload) }
            writeMeta(new)
        }
        onChange?()
    }

    /// Adds history from another app at its own dates, and says how many items are new and kept.
    /// Anything already here stays as it is, except that a pin is taken over.
    public func merge(_ found: [MaccyImport.Found], _ rule: Retention, now: Date = Date()) -> (new: Int, kept: Int) {
        var have = Dictionary(items.map { ($0.fingerprint, $0.id) }, uniquingKeysWith: { a, _ in a }), added = Set<UUID>()
        for f in found {
            if let id = have[f.item.fingerprint] {
                if f.item.pinned, let i = items.firstIndex(where: { $0.id == id }), !items[i].pinned { items[i].pinned = true; if !added.contains(id) { writeMeta(items[i]) } }
                continue
            }
            have[f.item.fingerprint] = f.item.id
            added.insert(f.item.id)
            items.append(f.item)
        }
        items.sort { $0.createdAt > $1.createdAt }
        // Before anything is written, so what is too old never reaches the disk.
        let keep = Set(items.map(\.id)).subtracting(expired(rule, now: now)).intersection(added)
        items.removeAll { added.contains($0.id) && !keep.contains($0.id) }
        for f in found where keep.contains(f.item.id) {
            write(name: "\(f.item.id).data") { try PropertyListEncoder.binary.encode(f.payload) }
            if let i = items.first(where: { $0.id == f.item.id }) { writeMeta(i) }
        }
        onChange?()
        return (added.count, keep.count)
    }

    /// Added a moment after the copy, because the editor has to be asked.
    public func setOrigin(_ id: UUID, language: String?, file: String?, line: Int?) {
        guard let i = items.firstIndex(where: { $0.id == id }), !items[i].sensitive, items[i].kind != .file else { return }
        items[i].language = language
        items[i].file = file
        items[i].fileLine = line
        if let language, !["text", "markdown"].contains(language), items[i].kind == .text, items[i].text.contains(where: \.isWhitespace) { items[i].kind = .code }
        writeMeta(items[i])
        onChange?()
    }

    public func payload(for id: UUID) -> ClipPayload? {
        queue.sync {
            let name = "\(id).data"
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let plain = try? vault.open(data, name: name) else { return nil }
            return try? PropertyListDecoder().decode(ClipPayload.self, from: plain)
        }
    }

    /// Masks an item that turned out to be a password.
    public func hide(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), !items[i].sensitive else { return }
        items[i].sensitive = true
        writeMeta(items[i])
        onChange?()
    }

    public func setPinned(_ id: UUID, _ pinned: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].pinned = pinned
        writeMeta(items[i])
        onChange?()
    }

    public func notePaste(_ ids: [UUID], into app: String?, at now: Date = Date()) {
        for id in ids {
            guard let i = items.firstIndex(where: { $0.id == id }) else { continue }
            items[i].lastPastedAt = now
            items[i].lastPastedApp = app
            writeMeta(items[i])
        }
    }

    public func setImageText(_ id: UUID, _ text: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].imageText = String(text.prefix(4000))
        writeMeta(items[i])
    }

    /// Hides an item at once but keeps its files for `undoWindow`, so `undoDelete` can bring it back.
    public static let undoWindow: TimeInterval = 300
    public func softDelete(_ id: UUID, now: Date = Date()) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        deleted.append((items.remove(at: i), now))
        rename(id, "meta", "deleted")
        onChange?()
    }

    public func undoDelete() -> ClipItem? {
        guard let last = deleted.popLast() else { return nil }
        rename(last.item.id, "deleted", "meta")
        // The same thing may have been copied again since.
        if items.contains(where: { $0.fingerprint == last.item.fingerprint }) { delete([last.item.id]); return nil }
        items.insert(last.item, at: items.firstIndex { $0.createdAt < last.item.createdAt } ?? items.count)
        onChange?()
        return last.item
    }

    private func rename(_ id: UUID, _ from: String, _ to: String) {
        queue.async { [directory] in
            try? FileManager.default.moveItem(at: directory.appendingPathComponent("\(id).\(from)"), to: directory.appendingPathComponent("\(id).\(to)"))
        }
    }

    public func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        queue.async { [directory] in
            for id in ids {
                for ext in ["meta", "data", "deleted"] {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).\(ext)"))
                }
            }
        }
        onChange?()
    }

    public func clear(keepPinned: Bool) {
        delete(Set(items.filter { !(keepPinned && $0.pinned) }.map(\.id) + deleted.map(\.item.id)))
        deleted = []
    }

    /// Pinned items never expire.
    public func prune(_ rule: Retention, now: Date = Date()) {
        var doomed = Set(deleted.filter { now.timeIntervalSince($0.at) > Self.undoWindow }.map(\.item.id))
        deleted.removeAll { doomed.contains($0.item.id) }
        doomed.formUnion(expired(rule, now: now))
        delete(doomed)
    }

    private func expired(_ rule: Retention, now: Date) -> Set<UUID> {
        var doomed = Set<UUID>(), kept = 0, bytes = 0
        for item in items where !item.pinned {
            let age = now.timeIntervalSince(item.createdAt)
            let expired = rule.maxAge.map { age > $0 } ?? false
            let secretExpired = item.sensitive && (rule.sensitiveAge.map { min(age, item.lastPastedAt.map(now.timeIntervalSince) ?? age) > $0 } ?? false)
            // The newest copy always stays, however large. A large one does not push out the small ones after it.
            let full = kept > 0 && bytes + item.byteCount > rule.maxBytes
            if expired || secretExpired || full || kept >= rule.maxItems { doomed.insert(item.id) } else { kept += 1; bytes += item.byteCount }
        }
        return doomed
    }

    public func flush() { queue.sync {} }

    private func writeMeta(_ item: ClipItem) { write(name: "\(item.id).meta") { try JSONEncoder().encode(item) } }

    private func write(name: String, _ make: @escaping () throws -> Data) {
        queue.async { [directory, vault, weak self] in
            do {
                try vault.seal(make(), name: name).write(to: directory.appendingPathComponent(name), options: .atomic)
            } catch {
                DispatchQueue.main.async { self?.onWriteError?(error) }
            }
        }
    }
}

extension PropertyListEncoder {
    static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e }
}
