import XCTest
@testable import EnmaCore

final class FitTests: XCTestCase {
    let md = "# Plan\n\nShip **today** with [notes](https://a.co/x?a=1&b=2)\nsecond line\n\n- one\n- two\n  - deep\n\n1. first\n2. second\n\n```swift\nlet a = 1 < 2\n```\n\n| a | b |\n|---|---|\n| 1 |  |\n"

    func testFormats() {
        XCTAssertEqual(TextFormat.of(md), .markdown)
        XCTAssertEqual(TextFormat.of("- milk\n- eggs"), .markdown)
        XCTAssertEqual(TextFormat.of("- name: web\n- image: nginx"), .plain)
        XCTAssertEqual(TextFormat.of("name,age,city\nSam,30,Leeds"), .csv)
        XCTAssertEqual(TextFormat.of("a\tb\n1\t2"), .tsv)
        XCTAssertEqual(TextFormat.of("Hello, Sam\nThanks, Jo"), .plain)
        XCTAssertEqual(TextFormat.of("{\"a\": 1}"), .json)
        XCTAssertEqual(TextFormat.of("# comment\nimport os\ndef run(x):\n    return x;\n"), .code)
        XCTAssertEqual(TextFormat.of("Meet at 3pm * bring snacks"), .plain)
        XCTAssertEqual(TextStats("Hello there, Sam.\nBye"), TextStats("Hello there, Sam.\nBye"))
        let s = TextStats("Hello there, Sam.\nBye"); XCTAssertEqual([s.words, s.characters, s.lines], [4, 21, 2])
    }
    func testHTML() {
        let h = Markdown.html(md)!
        for part in ["<h1>Plan</h1>", "Ship <b>today</b> with <a href=\"https://a.co/x?a=1&amp;b=2\">notes</a><br>second line", "<ul><li>one</li><li>two<ul><li>deep</li></ul></li></ul>",
                     "<ol><li>first</li><li>second</li></ol>", "<pre><code>let a = 1 &lt; 2</code></pre>", "<table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td></td></tr></table>"] {
            XCTAssertTrue(h.contains(part), "\(part) not in \(h)")
        }
        let chat = Markdown.html(md, chat: true)!
        XCTAssertTrue(chat.contains("<p><b>Plan</b></p>")); XCTAssertFalse(chat.contains("<table")); XCTAssertFalse(chat.contains("<h1"))
        XCTAssertFalse(Markdown.html("[x](javascript:alert(1)) and <script>hi</script>")!.contains("<script"))
        XCTAssertFalse(Markdown.html("[x](javascript:alert(1))")!.contains("href"))
    }
    func testPlain() {
        XCTAssertEqual(Markdown.plain(md), "Plan\n\nShip today with notes\nsecond line\n\n- one\n- two\n  - deep\n\n1. first\n2. second\n\nlet a = 1 < 2\n\na\tb\n1")
    }
    func testTerminal() {
        func t(_ s: String) -> PasteFit? { .make(s, kind: .text, for: .terminal) }
        XCTAssertEqual(t("npm test\n")?.change, .text("npm test")); XCTAssertNil(t("npm test"))
        XCTAssertEqual(t("$ cd x\n$ ls\n")?.change, .text("cd x\nls"))
        XCTAssertEqual(PasteFit.make("", kind: .file, paths: ["/a b/it's"], for: .terminal)?.change, .text("'/a b/it'\\''s'"))
        XCTAssertNil(PasteFit.make("", kind: .file, paths: ["/a/b"], for: .terminal))
        XCTAssertNil(PasteFit.make("", kind: .file, paths: ["/a b"], for: .other))
    }
    func testOtherPlaces() {
        XCTAssertNil(PasteFit.make(md, kind: .text, for: .other)); XCTAssertNil(PasteFit.make("just words", kind: .text, for: .chat))
        guard case .html(_, let plain)? = PasteFit.make(md, kind: .text, for: .chat)?.change else { return XCTFail() }
        XCTAssertEqual(plain, md)
        let csv = "name,note\nSam,\"a, b\"\nJo,x|y"
        XCTAssertEqual(PasteFit.make(csv, kind: .text, for: .spreadsheet)?.change, .text("name\tnote\nSam\ta, b\nJo\tx|y"))
        XCTAssertEqual(PasteFit.make(csv, kind: .text, for: .markdown)?.change, .text("| name | note |\n| --- | --- |\n| Sam | a, b |\n| Jo | x\\|y |"))
        XCTAssertEqual(Destination(bundleID: "com.tinyspeck.slackmacgap"), .chat); XCTAssertEqual(Destination(bundleID: nil), .other)
    }
}

final class ConfigTests: XCTestCase {
    func testEditsKeepEverythingElse() {
        var c = ConfigFile("# mine\ntheme = dark\n\n# rows = 8\nignore-app = a\nignore-app = b\nnonsense\n")
        XCTAssertEqual(c.value("theme"), "dark"); XCTAssertEqual(c.malformed, [7])
        c.set("theme", "light"); c.set("rows", "10"); c.set("new", "x")
        c.set("ignore-app", all: ["a", "c", "d"])
        XCTAssertEqual(c.text, "# mine\ntheme = light\n\n# rows = 8\nrows = 10\nignore-app = a\nignore-app = c\nignore-app = d\nnonsense\nnew = x\n")
        c.set("ignore-app", all: []); XCTAssertEqual(c.values("ignore-app"), [])
        XCTAssertEqual(ConfigFile("font-family = \"A B\"").value("font-family"), "A B")
        XCTAssertEqual(ConfigFile("accent = #ff0000").value("accent"), "#ff0000")
    }
}

final class ImageEditTests: XCTestCase {
    func testSizes() throws {
        let image = NSImage(size: NSSize(width: 400, height: 200), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let (w, h) = try XCTUnwrap(ImageEdit.size(png))
        func size(_ d: Data?) -> [Int]? { d.flatMap(ImageEdit.size).map { [$0.width, $0.height] } }
        XCTAssertEqual(size(ImageEdit.resize(png, longestSide: 100)), [100, 50])
        XCTAssertEqual(size(ImageEdit.resize(png, longestSide: 9000)), [w, h])
        XCTAssertEqual(size(ImageEdit.rotateRight(png)), [h, w])
        XCTAssertNil(ImageEdit.resize(Data("no".utf8), longestSide: 10))
    }
}
