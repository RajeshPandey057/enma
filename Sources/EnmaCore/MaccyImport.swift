import Foundation
import SQLite3

/// Reads the history of Maccy, so that switching does not mean starting over. Maccy's own file is never opened, only a copy.
public enum MaccyImport {
    public static let bundleID = "org.p0deje.Maccy"
    public struct Found: Sendable {
        public var item: ClipItem, payload: ClipPayload
    }
    public enum Problem: LocalizedError {
        case missing, blocked, unreadable
        public var errorDescription: String? {
            switch self {
            case .missing: "There is no Maccy history on this Mac."
            case .blocked: "macOS did not allow it. Import again, and choose Allow when it asks."
            case .unreadable: "This version of Maccy keeps its history in a way Enma cannot read."
            }
        }
    }

    /// The App Store and the website version are both sandboxed. The second place is for older ones.
    public static var places: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/Library/Containers/\(bundleID)/Data/Library/Application Support/Maccy/Storage.sqlite",
                "\(home)/Library/Application Support/Maccy/Storage.sqlite"].map { URL(fileURLWithPath: $0) }
    }

    /// Newest first. `appName` turns a bundle identifier into the name shown in the list.
    public static func read(_ places: [URL] = places, limit: Int, detectSecrets: Bool, keepPasswords: Bool, passwordApps: Set<String> = [],
                            appName: (String) -> String? = { _ in nil }) throws -> [Found] {
        let fm = FileManager.default
        // The copy is as private as the history itself, and is gone when this returns.
        let folder = fm.temporaryDirectory.appendingPathComponent("enma-import-\(UUID())")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("s.sqlite")
        var problem = Problem.missing
        guard places.contains(where: { place in
            do { try fm.copyItem(at: place, to: copy) } catch let e as CocoaError {
                if e.code != .fileReadNoSuchFile, e.code != .fileNoSuchFile { problem = .blocked }
                return false
            } catch { return false }
            // The newest copies may still be in the log beside it.
            for end in ["-wal", "-shm"] { try? fm.copyItem(atPath: place.path + end, toPath: copy.path + end) }
            return true
        }) else { throw problem }

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw Problem.unreadable }
        func rows(_ sql: String, _ id: Int64? = nil, _ each: (OpaquePointer) -> Void) throws {
            var s: OpaquePointer?
            defer { sqlite3_finalize(s) }
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Problem.unreadable }
            if let id { sqlite3_bind_int64(s, 1, id) }
            while true {
                switch sqlite3_step(s) {
                case SQLITE_ROW: each(s)
                case SQLITE_DONE: return
                default: throw Problem.unreadable
                }
            }
        }
        func string(_ s: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }

        var heads: [(id: Int64, app: String?, date: Date, pinned: Bool)] = []
        try rows("SELECT Z_PK, ZAPPLICATION, ZLASTCOPIEDAT, ZPIN FROM ZHISTORYITEM ORDER BY ZLASTCOPIEDAT DESC") {
            heads.append((sqlite3_column_int64($0, 0), string($0, 1), Date(timeIntervalSinceReferenceDate: sqlite3_column_double($0, 2)), string($0, 3)?.isEmpty == false))
        }
        var out: [Found] = [], loose = 0
        for h in heads {
            if !h.pinned { loose += 1; if loose > limit { continue } }
            var types = Set<String>(), one: [String: Data] = [:], files: [[String: Data]] = []
            try rows("SELECT ZTYPE, ZVALUE FROM ZHISTORYITEMCONTENT WHERE ZITEM = ? ORDER BY Z_PK", h.id) {
                guard let type = string($0, 0) else { return }
                types.insert(type)
                guard let bytes = sqlite3_column_blob($0, 1) else { return }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes($0, 1)))
                // Several files are kept as one item with an address for each.
                if type == PasteType.fileURL { files.append([type: data]) } else { one[type] = data }
            }
            let entries = files.isEmpty ? [one] : files
            guard let (read, payload) = ClipReader.read(entries.map { e in { e[$0] } }, types: types, sourceName: h.app.flatMap(appName), sourceBundleID: h.app,
                                                        detectSecrets: detectSecrets, keepPasswords: keepPasswords, fromPasswordApp: h.app.map(passwordApps.contains) ?? false) else { continue }
            var item = read
            item.createdAt = h.date
            item.pinned = h.pinned
            out.append(Found(item: item, payload: payload))
        }
        return out
    }
}
