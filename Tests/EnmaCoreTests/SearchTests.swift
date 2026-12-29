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
