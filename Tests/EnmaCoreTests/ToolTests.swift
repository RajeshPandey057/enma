import AppKit
import XCTest
@testable import EnmaCore

final class ToolTests: XCTestCase {
    func run(_ title: String, _ s: String) -> String? { Transforms.tools(for: s).first { $0.title == title }?.apply(s) }

    func testNumbers() {
        XCTAssertEqual(Numbers.parse("$1,240.50"), Decimal(string: "1240.5"))
        XCTAssertEqual(Numbers.parse("₹1,00,000"), 100000)
        XCTAssertEqual(Numbers.parse("(35)"), -35)
        for bad in ["1,5", "1.234,56", "12 apples", "", "50%", "2026-12-28"] { XCTAssertNil(Numbers.parse(bad), bad) }
        XCTAssertNil(Numbers.values(in: ["5"])); XCTAssertNil(Numbers.values(in: ["5", "x"]))
        XCTAssertEqual(Numbers.values(in: ["1\n2\n\n3"])?.count, 3)
        let r = Dictionary(uniqueKeysWithValues: Numbers.results([10, 4, 2]).map { ($0.name, $0.value) })
        XCTAssertEqual(r, ["Add": "16", "Multiply": "80", "Subtract": "4", "Divide": "1.25", "Average": "5.3333333333", "Median": "4"])
        XCTAssertNil(Numbers.results([1, 0]).first { $0.name == "Divide" })
        XCTAssertEqual(Numbers.results([Decimal(string: "0.1")!, Decimal(string: "0.2")!])[0].value, "0.3")
    }
    func testDetails() {
        XCTAssertEqual(Details.fields(texts: ["10", "20", "30"]).first, Field("Total", "60"))
        let f = Details.fields(texts: ["Invoice INV-2291, total $1,240.00, write to pay@example.com\nVendor: Acme Ltd"])
        for want in [Field("Vendor", "Acme Ltd"), Field("Amount", "$1,240.00"), Field("Reference", "INV-2291"), Field("Email", "pay@example.com")] {
            XCTAssertTrue(f.contains(want), "\(want) missing in \(f)")
        }
        XCTAssertTrue(Details.fields(texts: ["https://a.com/x?id=7"]).contains(Field("id", "7")))
    }
    func testText() {
        XCTAssertEqual(run("Title Case", "don't stop élan"), "Don't Stop Élan")
        XCTAssertEqual(run("Sentence case", "HELLO THERE. how ARE you"), "Hello there. How are you")
        XCTAssertEqual(run("camelCase", "user profile-image URL"), "userProfileImageUrl")
        XCTAssertEqual(run("snake_case", "userProfileImage"), "user_profile_image")
        XCTAssertEqual(run("Remove tracking", "https://a.com/p?id=1&utm_source=x&fbclid=2"), "https://a.com/p?id=1")
        XCTAssertNil(run("Remove tracking", "https://a.com/p?id=1"))
        XCTAssertEqual(run("Compact JSON", "{ \"b\": 1.10, \"a\": [ ], \"s\": \"x, y: z\" }"), "{\"b\":1.10,\"a\":[],\"s\":\"x, y: z\"}")
        XCTAssertEqual(run("Format JSON", "{\"b\":1,\"a\":{}}"), "{\n  \"b\": 1,\n  \"a\": {}\n}")
    }
    func testColors() {
        XCTAssertEqual(run("RGB", "#4F8EF7"), "rgb(79, 142, 247)")
        XCTAssertEqual(run("HSL", "#FF0000"), "hsl(0, 100%, 50%)")
        XCTAssertEqual(run("HSL", "#808080"), "hsl(0, 0%, 50%)")
        XCTAssertEqual(run("RGB", "#FF000080"), "rgba(255, 0, 0, 0.50)")
    }
    func testReadsTextInImage() throws {
        let image = NSImage(size: NSSize(width: 700, height: 160), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("Hello Enma 2026" as NSString).draw(at: NSPoint(x: 30, y: 45), withAttributes: [.font: NSFont.systemFont(ofSize: 60), .foregroundColor: NSColor.black])
            return true
        }
        XCTAssertEqual(Transforms.recognizeText(in: image.tiffRepresentation!), "Hello Enma 2026")
    }
    func testPane() {
        var m = RingMachine()
        _ = m.handle(.trigger(reverse: false), count: 3)
        _ = m.handle(.tools, count: 3)
        _ = m.handle(.tools, count: 3, options: 4)
        XCTAssertEqual(m.option, 1); XCTAssertEqual(m.index, 0)
        XCTAssertEqual(m.handle(.delete, count: 3, options: 4), .none)
        XCTAssertEqual(m.handle(.modifierReleased, count: 3, options: 4), .apply(.tools, 1))
        XCTAssertFalse(m.isOpen)
        _ = m.handle(.trigger(reverse: false), count: 3); _ = m.handle(.details, count: 3)
        XCTAssertEqual(m.handle(.cancel, count: 3, options: 2), .refresh); XCTAssertTrue(m.isOpen); XCTAssertEqual(m.pane, .list)
        // The key that opened the list goes back to it, on the next item.
        for input in [RingMachine.Input.details, .tools, .snippets, .ai, .keys] {
            m = RingMachine(); _ = m.handle(.trigger(reverse: false), count: 3); _ = m.handle(input, count: 3); _ = m.handle(input, count: 3, options: 4)
            XCTAssertEqual(m.handle(.trigger(reverse: false), count: 3, options: 4), .refresh)
            XCTAssertEqual(m.pane, .list); XCTAssertEqual(m.index, 1); XCTAssertEqual(m.option, 0)
            XCTAssertEqual(m.handle(.modifierReleased, count: 3), .paste(1))
        }
        _ = m.handle(.trigger(reverse: false), count: 3); _ = m.handle(.details, count: 3)
        _ = m.handle(.trigger(reverse: true), count: 3, options: 4); XCTAssertEqual(m.index, 2)
        m = RingMachine(); _ = m.handle(.trigger(reverse: false), count: 3); m.choose(2); XCTAssertEqual(m.option, 0)
        _ = m.handle(.tools, count: 3); m.choose(2); XCTAssertEqual(m.handle(.modifierReleased, count: 3, options: 4), .apply(.tools, 2))
        m = RingMachine(); _ = m.handle(.trigger(reverse: false), count: 0); _ = m.handle(.keys, count: 0)
        XCTAssertEqual(m.handle(.trigger(reverse: false), count: 0, options: 9), .refresh); XCTAssertEqual(m.pane, .list)
    }
}

final class FileTests: XCTestCase {
    var dir: URL!
    let pb = NSPasteboard(name: .init("enma-files-\(UUID())"))
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("enma files \(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir); pb.releaseGlobally() }

    func testCopiedFileKeepsRealPathAndNothingElse() throws {
        let file = dir.appendingPathComponent("big file.bin")
        try Data(count: 3_000_000).write(to: file)
        // Called through the runtime because Swift turns the reference back into a path when bridging to URL.
        let reference = try XCTUnwrap((file as NSURL).perform(#selector(NSURL.fileReferenceURL))?.takeUnretainedValue() as? NSURL)
        XCTAssertTrue(try XCTUnwrap(reference.absoluteString).contains("/.file/id="))
        let item = NSPasteboardItem()
        item.setData(reference.dataRepresentation, forType: .fileURL)
        item.setString("big file.bin", forType: .string)
        item.setData(Data(count: 500_000), forType: .tiff)
        pb.clearContents(); pb.writeObjects([item])

        let (clip, payload) = try XCTUnwrap(ClipReader.read(pb))
        XCTAssertEqual(clip.filePaths, [file.path])
        XCTAssertLessThan(payload.byteCount, 1000)
        ClipReader.write(payload, to: pb)
        XCTAssertEqual((pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.path), [file.path])
    }
    func testKinds() throws {
        func make(_ n: String, _ d: Data) throws -> String { let u = dir.appendingPathComponent(n); try d.write(to: u); return u.path }
        XCTAssertEqual(FileKind.of(try make("a.ts", Data("export const a = 1".utf8))), .text)
        XCTAssertEqual(FileKind.of(try make("Makefile", Data("all:".utf8))), .text)
        XCTAssertEqual(FileKind.of(try make("a.mp4", Data(count: 50))), .video)
        XCTAssertEqual(FileKind.of(try make("a.pdf", Data("%PDF".utf8))), .pdf)
        XCTAssertEqual(FileKind.of(try make("a.png", Data(count: 5))), .image)
        XCTAssertEqual(FileKind.of(try make("a.bin", Data(count: 5))), .other)
        XCTAssertEqual(FileKind.of(dir.path), .folder)
        XCTAssertEqual(FileKind.of("/nope/x"), .missing)
        XCTAssertEqual(FileKind.readText(try make("cut.txt", Data("ab✓".utf8)), limit: 4), "ab")
    }
}
