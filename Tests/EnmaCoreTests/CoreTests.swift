import AppKit
import CryptoKit
import XCTest
@testable import EnmaCore

final class RingMachineTests: XCTestCase {
    func testQuickTapPastesNewest() {
        var m = RingMachine()
        XCTAssertEqual(m.handle(.trigger(reverse: false), count: 3), .open)
        XCTAssertEqual(m.handle(.modifierReleased, count: 3), .paste(0))
        XCTAssertFalse(m.isOpen)
    }
    func testCyclesAndWraps() {
        var m = RingMachine()
        _ = m.handle(.trigger(reverse: false), count: 3)
        _ = m.handle(.trigger(reverse: true), count: 3)
        XCTAssertEqual(m.index, 2)
        _ = m.handle(.trigger(reverse: false), count: 3)
        XCTAssertEqual(m.index, 0)
    }
    func testSearchSurvivesReleaseThenConfirms() {
        var m = RingMachine()
        _ = m.handle(.trigger(reverse: false), count: 3)
        _ = m.handle(.next, count: 3)
        _ = m.handle(.beginSearch, count: 3)
        XCTAssertEqual(m.handle(.modifierReleased, count: 3), .none)
        _ = m.handle(.type("a"), count: 3)
        XCTAssertEqual(m.index, 0)
        XCTAssertEqual(m.handle(.confirm, count: 1), .paste(0))
    }
    func testEmptyRingNeverPastes() {
        var m = RingMachine()
        _ = m.handle(.trigger(reverse: false), count: 0)
        XCTAssertEqual(m.handle(.next, count: 0), .none)
        XCTAssertEqual(m.handle(.delete, count: 0), .none)
        XCTAssertEqual(m.handle(.modifierReleased, count: 0), .close)
    }
    func testClosedRingIgnoresKeys() {
        var m = RingMachine()
        for i in [RingMachine.Input.next, .delete, .confirm, .modifierReleased, .cancel] { XCTAssertEqual(m.handle(i, count: 3), .none) }
    }
}

final class ClassifierTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(Classifier.kind(of: "#4F8EF7"), .color)
        XCTAssertEqual(Classifier.kind(of: "https://example.com/a?b=1"), .link)
        XCTAssertEqual(Classifier.kind(of: "func a() -> Int {\n    return 1\n}"), .code)
        XCTAssertEqual(Classifier.kind(of: "Lunch at 3pm; bring the notes."), .text)
        XCTAssertEqual(Classifier.kind(of: "#hashtag"), .text)
    }
    func testSecrets() {
        for s in ["123456", "otpauth://totp/x?secret=ABC", "Tr0ub4dor&3x", "abcde1-fghijk-Lmnopq", "ghp_abcdefghijklmnop1234"] {
            XCTAssertTrue(Classifier.looksSensitive(s), s)
        }
        for s in ["hello world", "me2@example.com", "https://a.com/X1!b", "#112233", "Report2026.pdf", "/Users/Me/a1", "12345"] {
            XCTAssertFalse(Classifier.looksSensitive(s), s)
        }
        // The example on the website: not masked as a whole, and pasted without the token.
        let call = "curl -H \"Authorization: Bearer ghp_\(String(repeating: "x1", count: 18))\" api.github.com/user"
        XCTAssertFalse(Classifier.looksSensitive(call))
        XCTAssertEqual(Secrets.inside(call), ["GitHub token"])
        XCTAssertEqual(Secrets.hidden(call), "curl -H \"Authorization: Bearer [GitHub token removed]\" api.github.com/user")
    }
}

final class StoreTests: XCTestCase {
    var dir: URL!
    let vault = Vault(key: SymmetricKey(size: .bits256))
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-\(UUID())") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func add(_ s: String, to store: HistoryStore, at t: TimeInterval = 0, sensitive: Bool = false) -> UUID {
        let p = ClipPayload(items: [[PasteType.text: Data(s.utf8)]])
        let item = ClipItem(createdAt: Date(timeIntervalSince1970: t), kind: .text, title: s, text: s, sensitive: sensitive, fingerprint: p.fingerprint)
        store.add(item, payload: p)
        return item.id
    }

    func testRoundTripIsEncryptedOnDisk() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        let id = add("very-visible-marker", to: store)
        store.flush()
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            XCTAssertNil(try Data(contentsOf: f).range(of: Data("very-visible-marker".utf8)))
        }
        let again = try HistoryStore(directory: dir, vault: vault)
        XCTAssertEqual(again.items.map(\.id), [id])
        XCTAssertEqual(again.payload(for: id)?.string, "very-visible-marker")
        XCTAssertTrue(try HistoryStore(directory: dir, vault: Vault(key: SymmetricKey(size: .bits256))).items.isEmpty)
    }
    func testDuplicateMovesToFrontAndKeepsPin() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        let a = add("a", to: store, at: 1); _ = add("b", to: store, at: 2)
        store.setPinned(a, true)
        _ = add("a", to: store, at: 3)
        XCTAssertEqual(store.items.map(\.title), ["a", "b"])
        XCTAssertEqual(store.items[0].id, a); XCTAssertTrue(store.items[0].pinned)
    }
    func testRingOrderKeepsNewestFirst() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        let a = add("a", to: store, at: 1); _ = add("b", to: store, at: 2); _ = add("c", to: store, at: 3)
        store.setPinned(a, true)
        XCTAssertEqual(store.ringOrder.map(\.title), ["c", "a", "b"])
    }
    func testPasswordStaysWhileUsed() throws {
        let store = try HistoryStore(directory: dir, vault: vault), hour = 3600.0
        let id = add("secret", to: store, at: 0, sensitive: true), rule = Retention(maxItems: 9)
        store.notePaste([id], into: nil, at: Date(timeIntervalSince1970: 11 * hour))
        store.prune(rule, now: Date(timeIntervalSince1970: 20 * hour)); XCTAssertEqual(store.items.count, 1)
        store.prune(rule, now: Date(timeIntervalSince1970: 24 * hour)); XCTAssertEqual(store.items.count, 0)
    }
    func testPrune() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        let pin = add("pin", to: store, at: 0); store.setPinned(pin, true)
        _ = add("secret", to: store, at: 100, sensitive: true)
        for i in 1...4 { _ = add("t\(i)", to: store, at: 4000 + Double(i)) }
        store.prune(Retention(maxItems: 3, sensitiveAge: 3600), now: Date(timeIntervalSince1970: 4010))
        XCTAssertEqual(store.items.map(\.title), ["t4", "t3", "t2", "pin"])
        store.flush()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 8)
    }
    func testPruneBySize() throws {
        let store = try HistoryStore(directory: dir, vault: vault)
        func big(_ name: String, _ bytes: Int) -> UUID {
            store.add(ClipItem(kind: .image, title: name, byteCount: bytes, fingerprint: name), payload: ClipReader.text(name)); return store.items[0].id
        }
        store.setPinned(big("pin", 900), true)
        _ = big("small", 10); _ = big("large", 95); _ = big("new", 20)
        store.prune(Retention(maxBytes: 100)); XCTAssertEqual(store.items.map(\.title), ["new", "small", "pin"])
        _ = big("huge", 5000)
        store.prune(Retention(maxBytes: 100)); XCTAssertEqual(store.items.map(\.title), ["huge", "pin"])
    }
    func testMaskedItemsDoNotMatchByContent() {
        let i = ClipItem(kind: .text, title: "hunter2", text: "hunter2", sourceName: "Safari", sensitive: true)
        XCTAssertFalse(i.matches("hunter")); XCTAssertTrue(i.matches("safari"))
    }
}

final class ReaderTests: XCTestCase {
    // A private pasteboard: tests must never touch the real clipboard.
    let pb = NSPasteboard(name: .init("enma-tests-\(UUID())"))
    override func tearDown() { pb.releaseGlobally() }

    func testTextRoundTrip() throws {
        pb.clearContents(); pb.setString("naïve ✓", forType: .string)
        let (item, payload) = try XCTUnwrap(ClipReader.read(pb))
        XCTAssertEqual(item.title, "naïve ✓")
        pb.clearContents()
        XCTAssertTrue(ClipReader.write(payload, to: pb))
        XCTAssertEqual(pb.string(forType: .string), "naïve ✓")
    }
    func testPasswordsAreKeptMasked() throws {
        pb.clearContents(); pb.setString("x", forType: .string)
        pb.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        XCTAssertNil(ClipReader.read(pb, keepPasswords: false))
        let (item, payload) = try XCTUnwrap(ClipReader.read(pb, detectSecrets: false))
        XCTAssertTrue(item.sensitive); XCTAssertEqual(item.password, true); XCTAssertFalse(item.matches("x"))
        // Other clipboard apps must still see the mark after it is pasted from here.
        XCTAssertTrue(ClipReader.write(payload, to: pb))
        XCTAssertTrue(pb.types!.contains(.init(PasteType.concealed))); XCTAssertEqual(pb.string(forType: .string), "x")
        // Nobody chose to copy this.
        pb.setString("", forType: .init("org.nspasteboard.TransientType"))
        XCTAssertNil(ClipReader.read(pb))
        pb.clearContents(); pb.setString("plain words", forType: .string)
        XCTAssertEqual(ClipReader.read(pb, fromPasswordApp: true)?.0.sensitive, true)
    }
    func testFilesAndImages() throws {
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL, URL(fileURLWithPath: "/tmp/b.txt") as NSURL])
        let files = try XCTUnwrap(ClipReader.read(pb))
        XCTAssertEqual(files.0.kind, .file); XCTAssertEqual(files.0.filePaths, ["/tmp/a.txt", "/tmp/b.txt"])

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pb.clearContents(); pb.setData(rep.tiffRepresentation!, forType: .tiff)
        let image = try XCTUnwrap(ClipReader.read(pb))
        XCTAssertEqual(image.0.title, "Image 40 × 20"); XCTAssertNotNil(image.0.thumbnail)
        XCTAssertNotNil(image.1.first(PasteType.png)); XCTAssertNil(image.1.first(PasteType.tiff))
    }
}

final class KeychainTests: XCTestCase {
    /// Uses throwaway entries, never the app's own.
    func testKeyMovesToANewNameAndStays() throws {
        let old = "enma-test-\(UUID())", new = "enma-test-\(UUID())"
        defer { for s in [old, new] { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: s] as CFDictionary) } }
        let sealed = try Vault.fromKeychain(service: old).seal(Data("x".utf8), name: "a")
        XCTAssertEqual(try Vault.fromKeychain(service: new, earlier: old).open(sealed, name: "a"), Data("x".utf8))
        XCTAssertEqual(try Vault.fromKeychain(service: new).open(sealed, name: "a"), Data("x".utf8))
        XCTAssertEqual(try Vault.fromKeychain(service: old).open(sealed, name: "a"), Data("x".utf8), "the first entry is kept")
    }
}
