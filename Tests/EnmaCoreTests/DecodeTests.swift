import XCTest
@testable import EnmaCore

final class DecodeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000), india = TimeZone(identifier: "Asia/Kolkata")!
    private func read(_ s: String) -> Decoded? { Decode.read(s, now: now, zone: india) }
    private func field(_ s: String, _ name: String) -> String? { read(s)?.fields.first { $0.name == name }?.value }
    private func url64(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }

    func testTokens() {
        let head = url64(#"{"alg":"HS256","typ":"JWT"}"#)
        let token = head + "." + url64(#"{"sub":"42","name":"Zoë 日本","exp":1799996400,"iat":1799990000,"aud":["a","b"]}"#) + ".c2ln"
        for t in [token, "Bearer \(token)", "Authorization: Bearer \(token)\n"] {
            XCTAssertEqual(read(t)?.name, "jwt")
            XCTAssertEqual(field(t, "Subject"), "42"); XCTAssertEqual(field(t, "Audience"), "a, b")
            XCTAssertTrue(field(t, "Payload")!.contains("\"name\": \"Zoë 日本\""))
            XCTAssertTrue(field(t, "Expired")!.hasSuffix("1 hour ago")); XCTAssertNil(field(t, "Expires"))
            XCTAssertEqual(field(t, "Signature"), "HS256, not checked")
        }
        XCTAssertTrue(field(head + ".a.b.c.d", "Payload")!.contains("Encrypted"))
        XCTAssertNil(read("a.b.c")); XCTAssertNil(read("www.example.com"))
    }

    func testTimes() {
        for s in ["1766900000", "1766900000000", "1766900000000000", "1766900000000000000"] {
            XCTAssertEqual(field(s, "ISO 8601"), "2025-12-28T05:33:20Z", s)
            XCTAssertEqual(field(s, "UTC"), "Sun 28 Dec 2025, 05:33:20 UTC")
            XCTAssertTrue(field(s, "Local time")!.hasPrefix("Sun 28 Dec 2025, 11:03:20"))
        }
        // An Indian mobile number, a short number and a card number.
        for s in ["9876543210", "123456", "4111111111111111", "17669000001"] { XCTAssertNil(read(s), s) }

        func tool(_ s: String, _ t: String) -> String? { Transforms.encoders(for: s, zone: india).first { $0.title == t }?.apply(s) }
        for s in ["2025-12-28T05:33:20Z", "2025-12-28T11:03:20+05:30", "Sun, 28 Dec 2025 05:33:20 GMT", "2025-12-28 11:03:20", "2025-12-28T11:03:20.000"] { XCTAssertEqual(tool(s, "Unix time"), "1766900000", s) }
        XCTAssertEqual(tool("2025-12-28 05:33:20", "Unix time, if in UTC"), "1766900000"); XCTAssertNil(tool("2025-12-28T05:33:20Z", "Unix time, if in UTC"))
        XCTAssertEqual(tool("2025-12-28", "Unix time"), "1766860200"); XCTAssertEqual(tool("28 December 2025", "Unix time"), "1766860200")
        XCTAssertEqual(tool("2025-12-28T05:33:20.250Z", "Unix milliseconds"), "1766900000250")
        // Two readings, no date, or a date inside other words.
        for s in ["03/04/2026", "2026", "call me in 2026", "meet on 28 December 2025 please", "1.2.3", "May 5"] { XCTAssertNil(tool(s, "Unix time"), s) }
    }

    func testEncoded() {
        XCTAssertEqual(field("SGVsbG8gd29ybGQh", "Base64 decoded"), "Hello world!")
        XCTAssertEqual(field("eyJhIjoxfQ", "Base64 decoded"), "{\n  \"a\": 1\n}")
        XCTAssertTrue(field("iVBORw0KGgoAAAANSUhEUgAAAAE=", "Contains")!.hasPrefix("PNG picture"))
        XCTAssertEqual(field("data:text/plain;base64,aGk=", "Base64 decoded"), "hi")
        XCTAssertEqual(field("48656c6c6f", "Hex as text"), "Hello"); XCTAssertEqual(field("48 65 6C 6C 6F 21", "Hex as text"), "Hello!")
        XCTAssertEqual(field("a%20b%26c", "URL decoded"), "a b&c")
        XCTAssertEqual(field("&lt;b&gt; &amp;lt; &#39;&#x2014;", "HTML decoded"), "<b> &lt; '—")
        XCTAssertEqual(field(#"{\"a\":1,\"b\":\"caf\u00e9\"}"#, "Unescaped"), "{\n  \"a\": 1,\n  \"b\": \"café\"\n}")
        XCTAssertEqual(field("0xFF", "Decimal"), "255"); XCTAssertEqual(field("0b101", "Decimal"), "5")
        for s in ["password", "Hello world", "Username", "internationalization", "getUserByIdentifier", "HTTPServerDelegate", "100% sure & done;", "C:\\new\\users", "README.md", "2025", "hello", "abcdefgh", "12345678", "https://a.com/x%20y", "func a() {\n}", "", "ViewController", "RajeshPandey", "deadbeef"] { XCTAssertNil(read(s), "\(s) \(String(describing: read(s)))") }
    }

    func testHashesAndIDs() {
        XCTAssertTrue(field("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "Hash")!.contains("SHA-256"))
        XCTAssertTrue(field("ccf430d2f1b0c44298fc1c149afbf4c8996fb924", "Hash")!.contains("Git"))
        XCTAssertTrue(field("$2b$12$" + String(repeating: "a", count: 53), "Hash")!.contains("bcrypt"))
        XCTAssertEqual(field("017F22E2-79B0-7CC3-98C4-DC0C0C07398F", "ISO 8601"), "2022-02-22T19:22:22Z")
        XCTAssertEqual(field("C232AB00-9414-11EC-B3C8-9F6BDECED846", "ISO 8601"), "2022-02-22T19:22:22Z")
        XCTAssertEqual(field("1EC9414C-232A-6B00-B3C8-9F6BDECED846", "ISO 8601"), "2022-02-22T19:22:22Z")
        XCTAssertTrue(field("919108f7-52d1-4320-9bac-f847db4148a8", "Kind of ID")!.contains("random"))
        XCTAssertEqual(field("01ARZ3NDEKTSV4RRFFQ69G5FAV", "ISO 8601"), "2016-07-30T23:54:10.259Z")
        func enc(_ t: String, _ s: String) -> String? { Transforms.tools(for: s).first { $0.title == t }?.apply(s) }
        XCTAssertEqual(enc("SHA-256", "abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(enc("Encode as Base64", "hé"), "aMOp"); XCTAssertEqual(enc("Encode for a URL", "a b&é"), "a%20b%26%C3%A9")
    }

    func testDecodingIsQuick() {
        let long = String(repeating: "A line of ordinary text, 100% normal & \\n fine;\n", count: 4000)
        let start = Date(); for _ in 0..<5 { _ = Decode.read(long) }
        XCTAssertLessThan(Date().timeIntervalSince(start) / 5, 0.25)
        let short = Date(); for _ in 0..<200 { _ = Decode.read(String(long.prefix(300))) }
        print("SPEED decode 300 characters:", Date().timeIntervalSince(short) * 1000 / 200, "ms")
    }

    func testSaveNames() {
        XCTAssertEqual(SaveName.make("a/b: \"c\"\n", "txt"), "a b c.txt"); XCTAssertEqual(SaveName.make("../..", "md"), "Copied.md"); XCTAssertEqual(SaveName.make("", "png"), "Copied.png")
    }
}
