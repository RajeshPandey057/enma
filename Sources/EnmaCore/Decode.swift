import CryptoKit
import Foundation

/// Reads values that developers copy but people cannot read: tokens, timestamps, encoded text, IDs and hashes.
/// Shown under D. The way back, from readable to encoded, is in `Transforms` under X.
public struct Decoded: Equatable, Sendable {
    /// Short enough for the row of keys: "jwt", "time", "base64".
    public let name: String
    public let fields: [Field]
}

public enum Decode {
    /// Nil unless the whole text is one such value. Guesses must be right nearly always, so each has a strict shape.
    public static func read(_ text: String, now: Date = Date(), zone: TimeZone = .current) -> Decoded? {
        guard text.utf8.count <= 200_000 else { return nil }
        let s = text.trimmed
        guard s.count >= 3 else { return nil }
        return jwt(s, now, zone) ?? timestamp(s, now, zone) ?? identifier(s, now, zone) ?? hash(s) ?? number(s) ?? hex(s) ?? base64(s) ?? escaped(s)
    }

    // MARK: Tokens

    private static func jwt(_ raw: String, _ now: Date, _ zone: TimeZone) -> Decoded? {
        let s = raw.replacing(#"^(?i:authorization:\s*)?(?i:bearer)\s+"#) { _ in "" }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard [3, 5].contains(parts.count), let head = bytes(parts[0]).flatMap(text), let header = object(head), let algorithm = header["alg"] as? String else { return nil }
        let headerField = Field("Header", Transforms.json(head, pretty: true) ?? head)
        // Five parts means encrypted. Only the header can be read.
        guard parts.count == 3, let body = bytes(parts[1]).flatMap(text), let claims = object(body) else {
            return Decoded(name: "jwt", fields: [headerField, Field("Payload", "Encrypted, it cannot be read without the key")])
        }
        var out = [Field("Payload", Transforms.json(body, pretty: true) ?? body)]
        for (key, name) in [("exp", "Expires"), ("iat", "Issued"), ("nbf", "Valid from"), ("auth_time", "Signed in")] {
            guard let t = (claims[key] as? NSNumber)?.doubleValue, let d = date(seconds: t) else { continue }
            out.append(Field(key == "exp" && d < now ? "Expired" : name, "\(local(d, zone)), \(ago(d, now))"))
        }
        for (key, name) in [("sub", "Subject"), ("iss", "Issuer"), ("aud", "Audience"), ("scope", "Scope"), ("email", "Email")] {
            if let v = claims[key] as? String { out.append(Field(name, v)) } else if let v = claims[key] as? [String] { out.append(Field(name, v.joined(separator: ", "))) }
        }
        return Decoded(name: "jwt", fields: out + [headerField, Field("Signature", "\(algorithm), not checked")])
    }

    // MARK: Time

    private static func timestamp(_ s: String, _ now: Date, _ zone: TimeZone) -> Decoded? {
        guard s.range(of: #"^\d{10}(?:\.\d{1,9}|\d{3}|\d{6}|\d{9})?$"#, options: .regularExpression) != nil, let n = Double(s) else { return nil }
        let digits = s.prefix { $0 != "." }.count
        let unit = [10: "seconds", 13: "milliseconds", 16: "microseconds", 19: "nanoseconds"][digits] ?? "seconds"
        // 2001 to 2039. Beyond that, ten digits are more likely a phone number.
        guard let d = date(seconds: n / pow(10, Double(digits - 10))), (1_000_000_000..<2_200_000_000).contains(d.timeIntervalSince1970) else { return nil }
        return Decoded(name: "time", fields: times(d, now, zone) + [Field("Unit", "Unix time in \(unit)")])
    }

    private static func times(_ d: Date, _ now: Date, _ zone: TimeZone) -> [Field] {
        [Field("Local time", local(d, zone)), Field("UTC", local(d, .gmt)), Field("ISO 8601", iso(d)), Field("When", ago(d, now))]
    }

    private static func date(seconds t: Double) -> Date? { t > 0 && t < 253_402_300_800 ? Date(timeIntervalSince1970: t) : nil }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = format; f.isLenient = false
        return f
    }
    static func local(_ d: Date, _ zone: TimeZone) -> String { formatter(zone == .gmt ? "EEE d MMM yyyy, HH:mm:ss 'UTC'" : "EEE d MMM yyyy, HH:mm:ss zzz", zone).string(from: d) }
    static func iso(_ d: Date) -> String {
        let whole = abs(d.timeIntervalSince1970 - d.timeIntervalSince1970.rounded()) < 0.0005
        return formatter(whole ? "yyyy-MM-dd'T'HH:mm:ss'Z'" : "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", .gmt).string(from: d)
    }
    static func ago(_ d: Date, _ now: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        return f.localizedString(for: d, relativeTo: now)
    }

    /// A date someone wrote, and whether it said which time zone it is in. Nil for 03/04/2026, which has two readings.
    public static func date(from text: String, zone: TimeZone = .current) -> (date: Date, zoned: Bool)? {
        let s = text.trimmed
        guard (6...60).contains(s.count), !s.contains(where: \.isNewline), s.contains(where: \.isNumber) else { return nil }
        let parser = ISO8601DateFormatter()
        for o: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime, .withSpaceBetweenDateAndTime]] {
            parser.formatOptions = o
            if let d = parser.date(from: s) { return (d, true) }
        }
        for f in ["EEE, d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss zzz", "EEE MMM d HH:mm:ss zzz yyyy", "EEE d MMM yyyy, HH:mm:ss zzz"] {
            if let d = formatter(f, zone).date(from: s) { return (d, true) }
        }
        for f in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd"] {
            if let d = formatter(f, zone).date(from: s) { return (d, false) }
        }
        if let m = Details.matches(#"^(\d{1,2})[/.-](\d{1,2})[/.-]\d{2,4}\b"#, s).first, let a = Int(m[1]), let b = Int(m[2]), a <= 12, b <= 12, a != b { return nil }
        // Needs a year, or "May 5" would quietly mean this year.
        guard s.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) != nil, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let m = detector.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)), m.range.length == (s as NSString).length, m.duration == 0, let d = m.date else { return nil }
        // The detector gives noon when no time was written. Every other date without a time means midnight.
        guard s.range(of: #"\d:\d|\d\s*[ap]\.?m\b"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            var c = Calendar(identifier: .gregorian); c.timeZone = .current
            let day = c.dateComponents([.year, .month, .day], from: d)
            c.timeZone = zone
            return c.date(from: day).map { ($0, false) }
        }
        return (d, m.timeZone != nil)
    }

    // MARK: IDs, hashes and numbers

    private static func identifier(_ s: String, _ now: Date, _ zone: TimeZone) -> Decoded? {
        func made(_ kind: String, _ seconds: Double) -> Decoded? {
            guard let d = date(seconds: seconds) else { return nil }
            return Decoded(name: "id", fields: [Field("Kind of ID", "\(kind), it holds the time it was made")] + times(d, now, zone))
        }
        if s.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil {
            let h = s.replacingOccurrences(of: "-", with: "")
            func part(_ a: Int, _ n: Int) -> UInt64 { UInt64(h.dropFirst(a).prefix(n), radix: 16) ?? 0 }
            // Versions 1 and 6 count tenths of a microsecond from October 1582.
            func gregorian(_ t: UInt64) -> Double { (Double(t) - 122_192_928_000_000_000) / 10_000_000 }
            switch h.dropFirst(12).first {
            case "1": return made("UUID version 1", gregorian((part(13, 3) << 48) | (part(8, 4) << 32) | part(0, 8)))
            case "6": return made("UUID version 6", gregorian((part(0, 12) << 12) | part(13, 3)))
            case "7": return made("UUID version 7", Double(part(0, 12)) / 1000)
            case "4": return Decoded(name: "id", fields: [Field("Kind of ID", "UUID version 4, random")])
            case "3", "5": return Decoded(name: "id", fields: [Field("Kind of ID", "UUID version \(h.dropFirst(12).first!), made from a name")])
            default: return nil
            }
        }
        if s.range(of: #"^[01][0-9A-HJKMNP-TV-Z]{25}$"#, options: .regularExpression) != nil, s.contains(where: \.isLetter) {
            let digits = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
            let t = s.prefix(10).reduce(0.0) { $0 * 32 + Double(digits.firstIndex(of: $1) ?? 0) } / 1000
            guard (1_000_000_000..<2_200_000_000).contains(t) else { return nil }
            return made("ULID", t)
        }
        return nil
    }

    private static func hash(_ s: String) -> Decoded? {
        func found(_ kind: String) -> Decoded { Decoded(name: "hash", fields: [Field("Hash", "\(kind). One way, so nothing can decode it")]) }
        for (start, kind) in [(#"^\$2[abxy]?\$\d\d\$[./A-Za-z0-9]{53}$"#, "bcrypt password hash"), (#"^\$argon2(?:id|i|d)\$"#, "Argon2 password hash"), (#"^\$6\$"#, "SHA-512 password hash"), (#"^\$5\$"#, "SHA-256 password hash"),
                              (#"^sha256-[A-Za-z0-9+/]{43}=$"#, "SHA-256 checksum"), (#"^sha512-[A-Za-z0-9+/]{86}==$"#, "SHA-512 checksum")]
        where s.range(of: start, options: .regularExpression) != nil { return found(kind) }
        let h = s.replacing(#"^(?i:sha-?\d+|md5):"#) { _ in "" }
        guard h.allSatisfy({ $0.isASCII && $0.isHexDigit }), h.contains(where: \.isLetter), bytes(hex: h).flatMap(text) == nil,
              let kind = [32: "MD5 size", 40: "SHA-1 size, also used for Git commits", 56: "SHA-224 size", 64: "SHA-256 size", 96: "SHA-384 size", 128: "SHA-512 size"][h.count] else { return nil }
        return found(kind)
    }

    private static func number(_ s: String) -> Decoded? {
        let l = s.lowercased(), base = ["0x": 16, "0b": 2, "0o": 8][String(l.prefix(2))]
        guard let base, let n = UInt64(l.dropFirst(2).replacingOccurrences(of: "_", with: ""), radix: base) else { return nil }
        return Decoded(name: "number", fields: [Field("Decimal", "\(n)"), Field("Hexadecimal", "0x" + String(n, radix: 16, uppercase: true)), Field("Binary", "0b" + String(n, radix: 2))].filter { $0.value.lowercased() != l })
    }

    // MARK: Encoded text

    private static func hex(_ s: String) -> Decoded? {
        let h = s.replacing(#"^0x|[\s:]|\\x"#) { _ in "" }
        guard h.count >= 8, h.count.isMultiple(of: 2), let t = bytes(hex: h).flatMap(text) else { return nil }
        // Ten or more plain digits are far more often a number.
        guard h.contains(where: \.isLetter) || h != s else { return nil }
        return decoded("hex", "Hex as text", t)
    }

    private static func base64(_ raw: String) -> Decoded? {
        let link = raw.hasPrefix("data:") ? raw.range(of: ";base64,") : nil
        let s = String(link.map { raw[$0.upperBound...] } ?? raw[...]).filter { !$0.isWhitespace }
        // A sentence must not count, but wrapped Base64 has line breaks.
        guard link != nil || (s.count >= 8 && !raw.contains(" ")), let d = bytes(s) else { return nil }
        if let kind = file(d) { return Decoded(name: "base64", fields: [Field("Contains", "\(kind), \(ByteCountFormatter.string(fromByteCount: Int64(d.count), countStyle: .file))")]) }
        guard link != nil || s.hasSuffix("=") || (s.contains(where: \.isUppercase) && s.contains(where: \.isLowercase)), let t = text(d) else { return nil }
        return decoded("base64", "Base64 decoded", t)
    }

    private static func file(_ d: Data) -> String? {
        for (start, kind) in [([0x89, 0x50, 0x4E, 0x47], "PNG picture"), ([0xFF, 0xD8, 0xFF], "JPEG picture"), ([0x47, 0x49, 0x46, 0x38], "GIF picture"), ([0x25, 0x50, 0x44, 0x46], "PDF"), ([0x50, 0x4B, 3, 4], "ZIP archive"), ([0x1F, 0x8B, 8], "gzip data")] as [([UInt8], String)]
        where d.starts(with: start) { return kind }
        return nil
    }

    private static func escaped(_ s: String) -> Decoded? {
        if !Classifier.isLink(s), s.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil, let t = s.removingPercentEncoding, t != s { return decoded("url", "URL decoded", t) }
        // Text inside quotes in a program or log, with \n, \" or \u00e9 written out.
        if s.range(of: #"\\(?:["n]|u[0-9a-fA-F]{4})"#, options: .regularExpression) != nil, !s.contains(where: \.isNewline) {
            let quoted = s.hasPrefix("\"") && s.hasSuffix("\"") ? s : "\"\(s)\""
            if let t = try? JSONDecoder().decode(String.self, from: Data(quoted.utf8)), t != s { return decoded("escapes", "Unescaped", t) }
        }
        let t = entities(s)
        return t != s ? decoded("entities", "HTML decoded", t) : nil
    }

    private static func entities(_ s: String) -> String {
        guard s.contains("&"), s.contains(";") else { return s }
        let named = ["lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "amp": "&", "copy": "©", "ndash": "–", "mdash": "—", "hellip": "…", "euro": "€", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”"]
        // One pass, so "&amp;lt;" becomes "&lt;" and not "<".
        return s.replacing(#"&(?:#\d{1,7}|#[xX][0-9A-Fa-f]{1,6}|[a-z]{2,6});"#) { m in
            let name = String(m.dropFirst().dropLast())
            if let v = named[name] { return v }
            guard name.hasPrefix("#") else { return m }
            let code = name.dropFirst().lowercased().hasPrefix("x") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst())
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m
        }
    }

    // MARK: Parts

    private static func decoded(_ name: String, _ title: String, _ t: String) -> Decoded { Decoded(name: name, fields: [Field(title, Transforms.json(t, pretty: true) ?? t)]) }
    private static func object(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }

    /// Both alphabets, with or without the padding.
    private static func bytes(_ s: String) -> Data? {
        guard s.range(of: #"^[A-Za-z0-9+/_-]+={0,2}$"#, options: .regularExpression) != nil else { return nil }
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").filter { $0 != "=" }
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        return Data(base64Encoded: t)
    }
    private static func bytes(hex s: String) -> Data? {
        let c = Array(s.utf8)
        guard c.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: c.count / 2)
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let v = UInt8(String(decoding: c[i...i + 1], as: UTF8.self), radix: 16) else { return nil }
            out.append(v)
        }
        return out
    }
    /// Only if it is readable text. Random bytes hardly ever are.
    private static func text(_ d: Data) -> String? {
        guard !d.isEmpty, let s = String(data: d, encoding: .utf8), !s.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && !["\n", "\t", "\r"].contains($0) || $0.properties.generalCategory == .unassigned || $0.properties.generalCategory == .privateUse }) else { return nil }
        return s
    }
}

extension Transforms {
    /// From a readable value to the form a program wants.
    static func encoders(for text: String, zone: TimeZone = .current) -> [TextTool] {
        var out: [TextTool] = []
        func fixed(_ title: String, _ v: String) { out.append(TextTool(title: title) { _ in v }) }
        guard let (d, zoned) = Decode.date(from: text, zone: zone) else { return [] }
        let t = d.timeIntervalSince1970
        fixed("Unix time", "\(Int(t.rounded(.down)))"); fixed("Unix milliseconds", "\(Int((t * 1000).rounded()))"); fixed("ISO 8601 in UTC", Decode.iso(d))
        // Without a zone it was read as local time. Servers often mean UTC.
        if !zoned, let u = Decode.date(from: text, zone: .gmt)?.date { fixed("Unix time, if in UTC", "\(Int(u.timeIntervalSince1970))") }
        return out
    }

    /// For any text. Works on the exact text, a final line break included, as a program would.
    static let encodings: [TextTool] = [
        TextTool(title: "Encode as Base64") { Data($0.utf8).base64EncodedString() },
        TextTool(title: "Encode for a URL") { $0.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? $0 },
        TextTool(title: "SHA-256") { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() },
    ]
}
