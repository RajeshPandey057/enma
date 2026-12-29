import AppKit
import XCTest
@testable import EnmaCore

final class DevTests: XCTestCase {
    func testSchemes() throws {
        let json = ##"{ "name": "Mine", "background": "#101010", "foreground": "#eee", "black": "#000000", "red": "#FF0000", "green": "#00FF00", "yellow": "#FFFF00", "blue": "#0000FF", "purple": "#FF00FF", "cyan": "#00FFFF", "white": "#FFFFFF", "brightBlack": "#111111", "brightRed": "#FF0000", "brightGreen": "#00FF00", "brightYellow": "#FFFF00", "brightBlue": "#0000FF", "brightPurple": "#FF00FF", "brightCyan": "#00FFFF", "brightWhite": "#FFFFFF", }"##
        let s = try XCTUnwrap(Scheme(windowsTerminal: json))
        XCTAssertEqual(s.name, "Mine"); XCTAssertEqual(s.foreground, 0xEEEEEE); XCTAssertEqual(s.ansi[4], 0x0000FF); XCTAssertTrue(s.isDark)
        XCTAssertEqual(Scheme(ghostty: s.ghostty, name: "Mine"), s)
        XCTAssertNil(Scheme(ghostty: "background = #000000", name: "x"))
        // Dark blue on near-black is unreadable as published.
        XCTAssertLessThan(Scheme.contrast(0x0000FF, s.background), 3)
        XCTAssertGreaterThanOrEqual(Scheme.contrast(s.readable(0x0000FF, 4.5), s.background), 4.5)
        let list = try JSONSerialization.data(withJSONObject: [["name": "../a/b", "code": json.replacingOccurrences(of: ", ", with: ",<br>&nbsp;&nbsp;")], ["name": "bad", "code": "{}"]])
        XCTAssertEqual(Scheme.terminalSplash(list).map(\.name), [Scheme.fileName("../a/b")])
        XCTAssertFalse(Scheme.fileName("../a/b").contains("/"))
        for t in ["system", "Dracula", "dark:cyberdream,light:cyberdream-light", "dark:Nord"] { XCTAssertEqual(ThemeSetting(t)?.text, t) }
    }

    func testCalc() {
        for (q, a) in [("12 × 4.5 + 20", "74"), ("20% of 150", "30"), ("200 + 10%", "220"), ("(1 + 2) * 3 =", "9"), ("2^10", "1024"), ("-3 + 5", "2"), ("1,200 / 4", "300"), ("10 GB in MB", "10000 MB"),
                       ("100 C to F", "212 F"), ("90 min in h", "1.5 h"), ("$12 × 3", "36"), ("8 Mb in MB", "1 MB"), ("2 - 5 * 2", "-8")] {
            XCTAssertEqual(Calc.answer(q), a, q)
        }
        for q in ["2026-12-28", "555-1234", "(020) 7946-0958", "12/25", "192.168.1.1", "42", "-7", "hello", "1 / 0", "a + b", "5 km in kg", "v1.2-3", "12,5 + 1"] { XCTAssertNil(Calc.answer(q), q) }
        XCTAssertEqual(Calc.answer("10/4", strict: false), "2.5")
    }

    func testPad() {
        func run(_ s: String, _ e: Pad.Edit?) -> String? { e.map { (s as NSString).replacingCharacters(in: $0.range, with: $0.text) } }
        XCTAssertEqual(run("- one", Pad.newline("- one", at: 5)), "- one\n- ")
        XCTAssertEqual(run("- [x] a", Pad.newline("- [x] a", at: 7)), "- [x] a\n- [ ] ")
        XCTAssertEqual(run("a\n  9. b", Pad.newline("a\n  9. b", at: 8)), "a\n  9. b\n  10. ")
        XCTAssertEqual(run("- one\n- ", Pad.newline("- one\n- ", at: 8)), "- one\n")
        XCTAssertNil(Pad.newline("text", at: 4)); XCTAssertNil(Pad.newline("- one", at: 0)); XCTAssertNil(Pad.newline("", at: 0))
        XCTAssertEqual(run("buy", Pad.toggleCheck("buy", at: 3)), "- [ ] buy")
        XCTAssertEqual(run("- [ ] buy", Pad.toggleCheck("- [ ] buy", at: 9)), "- [x] buy")
        XCTAssertEqual(run("- [x] 😀", Pad.toggleCheck("- [x] 😀", at: 8)), "- [ ] 😀")
        XCTAssertEqual(run("- a", Pad.indent("- a", at: 3, out: false)), "  - a")
        XCTAssertEqual(run("  - a", Pad.indent("  - a", at: 0, out: true)), "- a")
        XCTAssertNil(Pad.indent("a", at: 1, out: false))
        XCTAssertEqual(Pad.answer("Tent: 12 × 4 =", at: 14), "48"); XCTAssertEqual(Pad.answer("- 5 km in m =", at: 13), "5000 m"); XCTAssertNil(Pad.answer("a = b", at: 5))
        XCTAssertEqual(Pad.appending("b", to: "a\n\n\n"), "a\n\nb\n"); XCTAssertEqual(Pad.appending("b", to: ""), "b\n")
        XCTAssertEqual(Fence.block("a\n```\nb", language: "typescript"), "````typescript\na\n```\nb\n````")
    }

    func testOrigin() throws {
        func pickle(_ d: [(String, String)]) -> Data {
            var b = Data()
            func int(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { b.append(contentsOf: $0) } }
            int(d.count)
            for s in d.flatMap({ [$0.0, $0.1] }) { let u = Array(s.utf16); int(u.count); u.forEach { v in withUnsafeBytes(of: v.littleEndian) { b.append(contentsOf: $0) } }; if u.count % 2 == 1 { b.append(contentsOf: [0, 0]) } }
            var out = Data(); withUnsafeBytes(of: UInt32(b.count).littleEndian) { out.append(contentsOf: $0) }
            return out + b
        }
        let data = pickle([("abc", "x"), ("vscode-editor-data", #"{"version":1,"mode":"typescript"}"#)])
        XCTAssertEqual(Origin.language(data), "typescript")
        for n in 0..<(data.count - 3) { XCTAssertNil(Origin.language(data.prefix(n))) }
        XCTAssertNil(Origin.language(Data(repeating: 255, count: 64)))
        XCTAssertEqual(Origin.page(Data("https://me:pw@a.com/x?utm_source=q&id=1".utf8)), "https://a.com/x?id=1")
        XCTAssertNil(Origin.page(Data("vscode-file://vscode-app/x.html".utf8)))

        let pb = NSPasteboard(name: .init("enma-test-\(UUID())")); defer { pb.releaseGlobally() }
        let i = NSPasteboardItem(); i.setString("total += 1", forType: .string); i.setData(data, forType: .init(Origin.customType)); i.setString("https://a.com/x", forType: .init(Origin.pageType))
        pb.clearContents(); pb.writeObjects([i])
        let item = try XCTUnwrap(ClipReader.read(pb)?.0)
        XCTAssertEqual(item.language, "typescript"); XCTAssertEqual(item.page, "https://a.com/x"); XCTAssertEqual(item.kind, .code)
    }

    func testReferences() {
        let r = CodeRef.all(in: "at main (/a/b/server.ts:42:7)\nsrc/x.swift:9: error: no\nlib/a.cs(12,3)\nhttps://h.com:8080 10:30 v1.2:3")
        XCTAssertEqual(r.map(\.path), ["/a/b/server.ts", "src/x.swift", "lib/a.cs"]); XCTAssertEqual(r.map(\.line), [42, 9, 12]); XCTAssertEqual(r[0].column, 7)
        XCTAssertNil(CodeRef(path: "no.swift", line: 1, column: nil).resolved(in: ["/tmp"]))
        XCTAssertEqual(GitHubLink.fields("https://github.com/o/r/pull/12/files").map(\.value), ["o/r#12", "gh pr checkout 12 -R o/r"])
        XCTAssertEqual(GitHubLink.fields("https://github.com/o/r").map(\.value), ["git clone https://github.com/o/r.git"])
        XCTAssertTrue(GitHubLink.fields("https://github.com/o/$(x)").isEmpty)
        XCTAssertEqual(KeyCombo("option+n")?.label, "⌥N"); XCTAssertNil(KeyCombo("n")); XCTAssertNil(KeyCombo(opening: "option+x")); XCTAssertEqual(KeyCombo(opening: "ctrl+alt+b")?.label, "⌃⌥B"); XCTAssertNil(KeyCombo("option+£"))
    }

    func testGitHubShortForms() {
        for (s, want) in [("vercel/next.js", "vercel/next.js"), (" cli/cli\n", "cli/cli"), ("o/r#12", "o/r/issues/12"), ("o/r@0a1b2c3", "o/r/commit/0a1b2c3"), ("actions/checkout@v4", "actions/checkout/tree/v4"),
                          ("git@github.com:o/r.git", "o/r"), ("ssh://git@github.com/o/r.git", "o/r"), ("Code-with-Beto/clio", "Code-with-Beto/clio")] {
            XCTAssertEqual(GitHubLink.url(for: s)?.absoluteString, "https://github.com/" + want, s)
        }
        for s in ["and/or", "24/7", "text/html", "src/main.swift", "a/b/c", "/etc/hosts", "~/x", "-a/b", "a-/b", "a_b/c", "o/..", "o/r?x", "see o/r", "https://github.com/o/r", "o/r#x", "o /r"] { XCTAssertNil(GitHubLink.url(for: s), s) }
        XCTAssertEqual(GitHubLink.fields("https://github.com/o/r/pull/12").first?.value, "o/r#12")
    }

    func testLinks() {
        let text = "See https://a.com/x, then (https://b.org/y_(z)) and www.c.net.\nAgain https://a.com/x plus config.json, me@d.com, main.rs and github.com/o/r"
        XCTAssertEqual(Links.all(in: text).map(\.absoluteString), ["https://a.com/x", "https://b.org/y_(z)", "https://www.c.net", "https://github.com/o/r"])
        XCTAssertEqual(Links.all(in: (1...10).map { "\($0). some words https://site\($0).com/p more" }.joined(separator: "\n")).count, 10)
        XCTAssertTrue(Links.all(in: "file:///etc/passwd javascript:alert(1) ssh://x.y/z").isEmpty)
    }

    func testSecrets() {
        // Built from pieces so that scanners do not take the test for a leak.
        let gh = "ghp_" + String(repeating: "a1", count: 18), aws = "AKIA" + "ABCDEFGHIJKLMNOP"
        XCTAssertEqual(Secrets.kinds(in: "use \(gh) and \(aws) then \(gh)"), ["GitHub token", "AWS key"])
        XCTAssertEqual(Secrets.hidden("a \(gh) b"), "a [GitHub token removed] b")
        XCTAssertEqual(Secrets.hidden("postgres://me:hunter22@db/x"), "postgres://me:[password in a link removed]@db/x")
        XCTAssertEqual(Secrets.hidden("NAME=x\nDB_PASSWORD=\"correcthorse\"\nB=1"), "NAME=x\nDB_PASSWORD=\"[secret setting removed]\"\nB=1")
        XCTAssertEqual(Secrets.kinds(in: "-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----"), ["private key"])
        for s in ["password: ask Sam", "const token = process.env.API_TOKEN", "API_KEY=$API_KEY", "let password = readPassword()", "https://a.com:8080/x@y", "the token count is 12000", "sk-short", "Reset your password: https://a.com"] {
            XCTAssertEqual(Secrets.kinds(in: s), [], s)
        }
    }

    func testFigures() {
        XCTAssertEqual(Numbers.facts("Price\n1,240.50\n310.5\n89\n42.75\n18.25\n960"), "Exact figures, already worked out: count 6, sum 2661, average 443.5, median 199.75, smallest 18.25, largest 1240.5.")
        XCTAssertTrue(Numbers.facts("3\t1\t2")!.contains("median 2,")); XCTAssertNil(Numbers.facts("a\tb\n1\t2\n3\t4")); XCTAssertNil(Numbers.facts("Call me at 5")); XCTAssertNil(Numbers.facts(""))
    }

    func testRecipes() {
        func n(_ s: String, _ p: [String] = []) -> Set<Recipe.Need> { Recipe.needs(of: s, paths: p) }
        XCTAssertTrue(n("{\"a\":1}").contains(.json)); XCTAssertTrue(n("a: 1\nb:\n  - 2\n").contains(.yaml)); XCTAssertFalse(n("Dear Sam:\nhello there\n").contains(.yaml))
        XCTAssertTrue(n("<?xml version=\"1.0\"?><a/>").contains(.xml)); XCTAssertEqual(n("<p>hi</p>").intersection([.html, .xml]), [.html])
        
        XCTAssertTrue(n("example.com").contains(.domain)); XCTAssertFalse(n("-x.com").contains(.domain)); XCTAssertEqual(n("", ["/a.PNG"]), [.files, .image]); XCTAssertEqual(n("", ["/a.png", "/b.txt"]), [.files])
        let all = [Recipe("a", "a", "a", [.any]), Recipe("b", "b", "b", brew: "b", [.json]), Recipe("c", "c", "c", brew: "c", [.json]), Recipe("d", "d", "d", [.pdf])]
        XCTAssertEqual(Recipe.suited(to: [.any, .json], installed: ["c"], from: all).map(\.title), ["c", "a", "b"])
        XCTAssertEqual(Set(Recipe.all.map(\.command)).count, Recipe.all.count); XCTAssertTrue(Recipe.all.allSatisfy { !$0.needs.isEmpty })
    }

    func testExamples() {
        func run(_ ex: [(String, String)], _ s: String) -> String? { Example.learn(ex.map { (from: $0.0, to: $0.1) })?.apply(s) }
        XCTAssertEqual(run([("John Smith", "Smith, John")], "Mary Jones"), "Jones, Mary")
        XCTAssertEqual(run([("john smith", "J. Smith")], "mary jones"), "M. Jones")
        XCTAssertEqual(run([("2026-12-28", "28/12/2026")], "2025-01-02"), "02/01/2025")
        XCTAssertEqual(run([("sam@example.com", "sam")], "li@other.org"), "li")
        XCTAssertEqual(run([("apple", "- [ ] apple")], "green pear"), "- [ ] green pear")
        XCTAssertEqual(run([("src/a/main.swift", "main")], "src/b/tool.swift"), "tool")
        // One example is ambiguous here. The second settles it.
        XCTAssertEqual(run([("John Smith", "Smith"), ("Mary Ann Lee", "Lee")], "Al B C Dee"), "Dee")
        XCTAssertNil(run([("a", "b"), ("c", "zz")], "d"))
        XCTAssertNil(run([("John Smith", "Smith, John")], "Prince"))
        let long = String(repeating: "word ", count: 20), t = Date()
        XCTAssertNotNil(run([(long, long + "end")], long)); XCTAssertNil(run([(long + long, "x")], long))
        XCTAssertLessThan(Date().timeIntervalSince(t), 3)
    }

    func testTrailAndPack() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        func item(_ s: String, _ m: Double, _ k: ClipKind = .text, secret: Bool = false) -> ClipItem { ClipItem(createdAt: t.addingTimeInterval(m * 60), kind: k, title: s, text: s, sourceName: "Mail", sensitive: secret) }
        let all = [item("late", 100), item("b", 10), item("a", 0), item("pw", 5, secret: true)]
        XCTAssertEqual(Trail.stretches(all).map { $0.map(\.title) }, [["late"], ["a", "b"]])
        XCTAssertFalse(Trail.markdown(all).contains("pw")); XCTAssertTrue(Trail.markdown(all).contains(" a (Mail)"))
        var code = item("let a = 1", 0, .code); code.language = "swift"; code.file = "/x/a.swift"; code.fileLine = 3
        let pack = ContextPack.text([.init(item: code, body: "let a = 1"), .init(item: item("", 0, .image), body: ""), .init(item: item("", 0, .file), body: "TOKEN=abcdefgh1234", file: "/x/.env")])
        XCTAssertTrue(pack.hasPrefix("### 1. Code from /x/a.swift:3\n\n```swift\nlet a = 1\n```\n\n### 2. Picture from Mail\n\n(attached)"))
        XCTAssertFalse(pack.contains("abcdefgh1234"))
    }

    func testAgentPaste() {
        func fit(_ s: String, _ k: ClipKind, _ l: String? = nil, _ p: [String] = [], _ d: Destination) -> PasteFit.Change? { PasteFit.make(s, kind: k, paths: p, language: l, for: d)?.change }
        XCTAssertEqual(fit("let a = 1\nlet b = 2", .code, "swift", [], .agent), .text("```swift\nlet a = 1\nlet b = 2\n```"))
        XCTAssertNil(fit("npm run dev", .code, nil, [], .claude))
        XCTAssertNil(fit("Hello\nthere", .text, nil, [], .claude))
        XCTAssertEqual(fit("", .file, nil, ["/a/b.ts", "/a/c d.ts"], .claude), .text("@/a/b.ts @\"/a/c d.ts\" "))
        XCTAssertEqual(fit("", .file, nil, ["/a/c d.ts"], .codex), .text("'/a/c d.ts'"))
    }
}
