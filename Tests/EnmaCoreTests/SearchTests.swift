import AppKit
import CryptoKit
import XCTest
@testable import EnmaCore

final class SearchTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
    func hit(_ q: String, _ i: ClipItem) -> Bool { Query(q).matches(i, now: now, calendar: utc) }

    func testFilters() {
        var i = ClipItem(createdAt: now.addingTimeInterval(-86_400), kind: .image, title: "Image 10 × 10", sourceName: "Figma")
        i.imageText = "Quarterly revenue"
        for q in ["type:image", "type:im", "app:fig", "date:yesterday", "date:week", "revenue", "type:image app:figma quarterly", "type:", "app:"] { XCTAssertTrue(hit(q, i), q) }
        for q in ["type:link", "type:nonsense", "app:safari", "date:today", "is:pinned", "type:image zebra"] { XCTAssertFalse(hit(q, i), q) }
        i.pinned = true; XCTAssertTrue(hit("is:pinned", i))
        XCTAssertEqual(Query("10:30 note:x").words, ["10:30", "note:x"])
    }
    func testFileTypes() {
        func f(_ p: String) -> ClipItem { ClipItem(kind: .file, title: p, filePaths: [p]) }
        XCTAssertTrue(hit("type:image", f("/a/b.png"))); XCTAssertTrue(hit("type:video", f("/a/b.mp4")))
        XCTAssertTrue(hit("type:folder", f("/a/b"))); XCTAssertTrue(hit("type:code", f("/a/b.ts"))); XCTAssertFalse(hit("type:video", f("/a/b.ts")))
    }
    func testCycling() {
        XCTAssertEqual(Query.cyclingType(in: ""), "type:text ")
        XCTAssertEqual(Query.cyclingType(in: "type:text foo"), "type:link foo")
        XCTAssertEqual(Query.cyclingType(in: "type:color foo"), "foo")
    }
    func testSecretStaysUnsearchable() {
        let i = ClipItem(kind: .text, title: "hunter2", text: "hunter2", sourceName: "Safari", sensitive: true)
        XCTAssertFalse(hit("type:text hunter", i)); XCTAssertTrue(hit("app:safari", i))
    }
    func testSnippets() {
        let s = Snippet(name: "n", text: "Hi {clipboard} on {date}").expanded(now: now, clipboard: "{time}")
        XCTAssertTrue(s.hasPrefix("Hi {time} on ")); XCTAssertFalse(s.contains("{date}"))
    }
    func testForgetRule() {
        func i(_ s: String, _ kind: ClipKind = .text, pinned: Bool = false, age: Double = 40) -> Bool {
            ClipItem(createdAt: now.addingTimeInterval(-age), kind: kind, title: s, text: s, pinned: pinned).shouldForgetAfterClear(now: now)
        }
        XCTAssertTrue(i("hunter2")); XCTAssertFalse(i("hunter2", pinned: true)); XCTAssertFalse(i("hunter2", age: 900))
        XCTAssertFalse(i("two\nlines")); XCTAssertFalse(i("https://a.com", .link)); XCTAssertFalse(i(String(repeating: "a", count: 500)))
    }
}

final class UndoTests: XCTestCase {
    var dir: URL!
    let vault = Vault(key: SymmetricKey(size: .bits256))
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-undo-\(UUID())") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    func add(_ s: String, _ store: HistoryStore, _ t: Double) -> UUID {
        let p = ClipReader.text(s), i = ClipItem(createdAt: Date(timeIntervalSince1970: t), kind: .text, title: s, text: s, fingerprint: p.fingerprint)
        store.add(i, payload: p); return i.id
    }
    func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path) }

    func testUndoRestoresPlaceAndContent() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        _ = add("a", store, 1); let b = add("b", store, 2); _ = add("c", store, 3)
        store.softDelete(b)
        XCTAssertEqual(store.items.map(\.title), ["c", "a"])
        XCTAssertEqual(store.undoDelete()?.id, b)
        XCTAssertEqual(store.items.map(\.title), ["c", "b", "a"]); XCTAssertEqual(store.payload(for: b)?.string, "b")
        XCTAssertNil(store.undoDelete())
        XCTAssertEqual(try HistoryStore(directory: dir, vault: vault).items.count, 3)
    }
    func testDeletedIsGoneAfterRestartOrWindow() throws {
        let first = try HistoryStore(directory: dir, vault: vault)
        first.softDelete(add("a", first, 1)); first.flush()
        XCTAssertTrue(try HistoryStore(directory: dir, vault: vault).items.isEmpty); XCTAssertEqual(try files(), [])
        let store = try HistoryStore(directory: dir, vault: vault)
        let b = add("b", store, 2); store.softDelete(b, now: Date(timeIntervalSince1970: 0))
        store.prune(Retention(), now: Date(timeIntervalSince1970: 301)); store.flush()
        XCTAssertNil(store.undoDelete()); XCTAssertEqual(try files(), [])
    }
    func testClearAlsoEmptiesUndo() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        store.softDelete(add("a", store, 1)); store.clear(keepPinned: true); store.flush()
        XCTAssertNil(store.undoDelete()); XCTAssertEqual(try files(), [])
    }
    func testSnippetFile() throws {
        _ = try HistoryStore(directory: dir, vault: vault)
        let file = SnippetFile(directory: dir, vault: vault), all = [Snippet(name: "sig", text: "Best, me")]
        try file.save(all)
        XCTAssertEqual(file.load(), all)
        XCTAssertNil(try Data(contentsOf: dir.appendingPathComponent("snippets.box")).range(of: Data("Best".utf8)))
        XCTAssertEqual(SnippetFile(directory: dir, vault: Vault(key: SymmetricKey(size: .bits256))).load(), [])
        XCTAssertEqual(try files().filter { $0.contains("unreadable") }.count, 1)
    }
}

final class MaccyImportTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-maccy-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func read(_ file: URL, limit: Int = 500) throws -> [MaccyImport.Found] {
        try MaccyImport.read([file], limit: limit, detectSecrets: true, keepPasswords: true, passwordApps: ["com.bitwarden.desktop"]) { $0 == "com.apple.Safari" ? "Safari" : nil }
    }
    private func hex(_ s: String) -> String { "X'" + s.utf8.map { String(format: "%02x", $0) }.joined() + "'" }

    /// The tables as Core Data lays them out for Maccy's two kinds of record.
    private func sample(now: Date) throws -> URL {
        let file = dir.appendingPathComponent("Storage.sqlite")
        func ago(_ days: Double) -> Double { now.timeIntervalSinceReferenceDate - days * 86_400 }
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE ZHISTORYITEM (Z_PK INTEGER PRIMARY KEY, ZLASTCOPIEDAT TIMESTAMP, ZAPPLICATION VARCHAR, ZPIN VARCHAR, ZTITLE VARCHAR);
        CREATE TABLE ZHISTORYITEMCONTENT (Z_PK INTEGER PRIMARY KEY, ZITEM INTEGER, ZTYPE VARCHAR, ZVALUE BLOB);
        INSERT INTO ZHISTORYITEM VALUES (1,\(ago(1)),'com.apple.Safari',NULL,'a'),(2,\(ago(90)),NULL,'b','b'),(3,\(ago(30)),NULL,NULL,'c'),(4,\(ago(0.1)),'com.bitwarden.desktop',NULL,'d'),(5,\(ago(2)),NULL,NULL,'e'),(6,\(ago(3)),NULL,NULL,'f');
        INSERT INTO ZHISTORYITEMCONTENT VALUES (1,1,'public.utf8-plain-text',\(hex("from safari"))),(2,1,'public.html',\(hex("<b>from safari</b>"))),
          (3,2,'public.utf8-plain-text',\(hex("pinned"))),(4,3,'public.utf8-plain-text',\(hex("a month old"))),(5,4,'public.utf8-plain-text',\(hex("plainword"))),
          (6,5,'public.file-url',\(hex("file:///tmp/a%20b.txt"))),(7,5,'public.file-url',\(hex("file:///tmp/c.txt"))),(8,6,'public.utf8-plain-text',NULL);
        """
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); p.arguments = [file.path, sql]; p.standardOutput = Pipe()
        try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
        return file
    }

    func testReadsCopiesPinsFilesAndPasswords() throws {
        let found = try read(sample(now: Date()))
        XCTAssertEqual(found.map(\.item.title), ["plainword", "from safari", "a b.txt + 1 more", "a month old", "pinned"], "the empty one is skipped")
        XCTAssertEqual(found.map(\.item.pinned), [false, false, false, false, true])
        XCTAssertEqual(found[0].item.password, true); XCTAssertTrue(found[0].item.sensitive)
        XCTAssertEqual(found[1].item.sourceName, "Safari"); XCTAssertNotNil(found[1].payload.first(PasteType.html))
        XCTAssertEqual(found[2].item.filePaths, ["/tmp/a b.txt", "/tmp/c.txt"])
        XCTAssertEqual(try read(sample2(), limit: 1).map(\.item.title), ["plainword", "pinned"], "pins are not counted")
    }
    private func sample2() -> URL { dir.appendingPathComponent("Storage.sqlite") }

    func testMergeKeepsWhatIsHereAndDropsWhatIsTooOld() throws {
        let now = Date(), h = dir.appendingPathComponent("h"), vault = Vault(key: SymmetricKey(size: .bits256))
        let store = try HistoryStore(directory: h, vault: vault), found = try read(sample(now: now)), week = Retention(maxAge: 7 * 86_400)
        store.add(ClipItem(createdAt: now, kind: .text, title: "from safari", sourceName: "Mine", fingerprint: ClipReader.text("from safari").fingerprint), payload: ClipReader.text("from safari"))
        let first = store.merge(found, week, now: now)
        XCTAssertEqual(first.new, 4); XCTAssertEqual(first.kept, 3)
        XCTAssertEqual(store.items.map(\.title), ["from safari", "plainword", "a b.txt + 1 more", "pinned"])
        XCTAssertEqual(store.items[0].sourceName, "Mine")
        let again = store.merge(found, Retention(), now: now)
        XCTAssertEqual(again.new, 1); XCTAssertEqual(again.kept, 1)
        store.flush()
        let reopened = try HistoryStore(directory: h, vault: vault)
        XCTAssertEqual(reopened.items.count, 5)
        XCTAssertEqual(reopened.payload(for: reopened.items[1].id)?.string, "plainword")
    }

    func testProblemsAreNamed() throws {
        XCTAssertThrowsError(try read(dir.appendingPathComponent("none"))) { XCTAssertEqual($0 as? MaccyImport.Problem, .missing) }
        let bad = dir.appendingPathComponent("bad"); try Data("not a database".utf8).write(to: bad)
        XCTAssertThrowsError(try read(bad)) { XCTAssertEqual($0 as? MaccyImport.Problem, .unreadable) }
    }

    /// A file made by SwiftData itself, given only when checking by hand.
    func testRealFile() throws {
        guard let f = ProcessInfo.processInfo.environment["ENMA_MACCY"] else { throw XCTSkip("no sample") }
        XCTAssertEqual(try read(URL(fileURLWithPath: f)).map(\.item.title), ["two", "one"])
    }
}
