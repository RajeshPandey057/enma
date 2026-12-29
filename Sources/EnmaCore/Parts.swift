import Foundation

/// One piece of an address, a contact or a similar copy.
public struct Part: Equatable, Sendable {
    public let name: String, value: String
    /// Another way to write a piece that is already there. Offered by itself, but not when pasting one after another.
    public let extra: Bool
    /// A password or key. It can be pasted, but is never drawn.
    public let hidden: Bool
    public init(_ name: String, _ value: String, extra: Bool = false, hidden: Bool = false) {
        self.name = name; self.value = value; self.extra = extra; self.hidden = hidden
    }
}

/// A copy taken apart, for forms that want each piece in its own field.
public struct Parts: Equatable, Sendable {
    /// What it is, as in "split the address".
    public let kind: String
    public let all: [Part]
    /// The pieces to paste one after another.
    public var steps: [Part] { all.filter { !$0.extra } }

    init?(_ kind: String, _ all: [Part]) {
        var seen: [Part] = []
        for p in all where !p.value.trimmed.isEmpty { seen.append(p) }
        guard seen.count > 1 else { return nil }
        self.kind = kind; self.all = seen
    }

    /// Nil when there is nothing to take apart, or when it could be read in two ways.
    public static func split(_ text: String, code: Bool = false) -> Parts? {
        // This runs on every move in the ring.
        guard text.utf8.count <= 5000 else { return nil }
        let s = text.trimmed
        guard s.count >= 5 else { return nil }
        if let p = gitHub(s) ?? database(s) { return p }
        if Classifier.isLink(s) { return nil }
        if let p = email(s) ?? phone(s) ?? amount(s) ?? date(s) ?? json(s) ?? settings(s) { return p }
        if code { return nil }
        return table(text) ?? list(s) ?? contact(s)
    }

    /// Every line by itself. Only for someone who asks, because most text has lines.
    public static func lines(_ text: String) -> Parts? {
        guard text.utf8.count <= 5000 else { return nil }
        return Parts("lines", numbered("Line", text.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }))
    }

    // MARK: Lists

    private static func numbered(_ name: String, _ values: [String]) -> [Part] {
        values.enumerated().map { Part("\(name) \($0.offset + 1)", $0.element, hidden: !Secrets.kinds(in: $0.element).isEmpty) }
    }

    /// Bulleted, numbered and checkbox lists, without their marks. A heading above or between is left out.
    private static func list(_ s: String) -> Parts? {
        guard !s.contains("```"), !s.contains("~~~") else { return nil }
        var items: [String] = [], others = 0, open = false
        for raw in s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) {
            let line = raw.trimmed
            if line.isEmpty { open = false; continue }
            if let m = Details.matches(#"^(?:[-*+•◦▪‣·–]|\d{1,3}[.)])\s+(?:\[[ xX]\]\s+)?(\S.*)$"#, line).first { items.append(m[1]); open = true }
            // An indented line goes on with the item above it.
            else if open, raw.first?.isWhitespace == true { items[items.count - 1] += " " + line }
            else { others += 1; open = false }
        }
        // A page with a short list in it is not a list.
        guard items.count > 1, items.count > others else { return nil }
        return Parts("list", numbered("Item", items.map(Markdown.inline)))
    }

    // MARK: Links and settings

    private static func gitHub(_ s: String) -> Parts? {
        guard Classifier.isLink(s), let u = URLComponents(string: s), ["github.com", "www.github.com"].contains(u.host?.lowercased() ?? "") else { return nil }
        let p = u.path.split(separator: "/").map(String.init)
        guard p.count >= 2, !["settings", "orgs", "topics", "features", "marketplace", "sponsors", "search", "users"].contains(p[0]) else { return nil }
        let repo = p[1].hasSuffix(".git") ? String(p[1].dropLast(4)) : p[1]
        var out = [Part("Owner", p[0]), Part("Repository", repo), Part("Owner and repository", "\(p[0])/\(repo)", extra: true)]
        if p.count >= 4 {
            switch p[2] {
            case "blob", "tree", "blame", "raw":
                // A branch may contain a slash, and the link does not say where it ends. The first piece is right for most.
                out.append(Part(isCommit(p[3]) ? "Commit" : "Branch", p[3]))
                if p.count > 4 { out.append(Part(p[2] == "tree" ? "Folder" : "File", p[4...].joined(separator: "/"))) }
                if let line = u.fragment.flatMap({ Details.matches(#"^L(\d+)"#, $0).first }) { out.append(Part("Line", line[1])) }
            case "commit": out.append(Part("Commit", p[3]))
            case "issues" where p[3].allSatisfy(\.isNumber): out.append(Part("Issue", p[3]))
            case "pull" where p[3].allSatisfy(\.isNumber): out.append(Part("Pull request", p[3]))
            case "releases" where p.count > 4 && p[3] == "tag": out.append(Part("Tag", p[4]))
            default: break
            }
        }
        return Parts("link", out)
    }
    private static func isCommit(_ s: String) -> Bool { s.count == 40 && s.allSatisfy { $0.isASCII && $0.isHexDigit } }

    private static func database(_ s: String) -> Parts? {
        let kinds = ["postgres", "postgresql", "mysql", "mariadb", "mongodb", "mongodb+srv", "redis", "rediss", "amqp", "amqps", "sqlserver", "mssql", "cockroachdb"]
        guard !s.contains(where: \.isWhitespace), let u = URLComponents(string: s), let scheme = u.scheme?.lowercased(), kinds.contains(scheme), let host = u.host else { return nil }
        let name = u.path.split(separator: "/").first.map(String.init) ?? ""
        return Parts("address", [Part("Host", host), Part("Port", u.port.map(String.init) ?? ""), Part("User", u.user ?? ""), Part("Password", u.password ?? "", hidden: true), Part("Database", name)])
    }

    private static func isSecret(_ name: String, _ value: String) -> Bool {
        name.range(of: #"(?i)secret|token|passw|pwd|api[_-]?key|private[_-]?key"#, options: .regularExpression) != nil || !Secrets.kinds(in: value).isEmpty
    }

    private static func json(_ s: String) -> Parts? {
        guard s.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return nil }
        // The parser forgets the order, and a form follows it.
        func place(_ key: String) -> Int { (s as NSString).range(of: "\"\(key)\"").location }
        let parts = o.keys.sorted { (place($0), $0) < (place($1), $1) }.compactMap { k -> Part? in
            let v: String
            switch o[k] {
            case let t as String: v = t
            case let n as NSNumber: v = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
            default: return nil
            }
            return Part(k, v, hidden: isSecret(k, v))
        }
        return Parts("fields", parts)
    }

    /// Lines such as NAME=value, or "Name: value". Every line has to be one.
    private static func settings(_ s: String) -> Parts? {
        let lines = s.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard lines.count > 1 else { return nil }
        for pattern in [#"^(?:export\s+)?([A-Za-z_][\w.-]*)\s*=(?!=)\s*(.*)$"#, #"^([\p{L}][\p{L}\p{N} /#._-]{0,30}):[ \t]+(\S.*)$"#] {
            let found = lines.compactMap { Details.matches(pattern, $0).first }
            guard found.count == lines.count else { continue }
            return Parts("fields", found.map { m in
                var v = m[2].trimmed
                if v.count > 1, let q = v.first, q == v.last, "\"'".contains(q) { v = String(v.dropFirst().dropLast()) }
                return Part(m[1], v, hidden: isSecret(m[1], v))
            })
        }
        return nil
    }

    private static func table(_ text: String) -> Parts? {
        let rows = text.trimmingCharacters(in: .newlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { String($0).trimmed } }
        guard rows[0].count > 1, rows.allSatisfy({ $0.count == rows[0].count }), rows.count * rows[0].count <= 60 else { return nil }
        // Two rows whose first has no digits are read as names and values.
        if rows.count == 2, rows[0].allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNumber) }), rows[1].contains(where: { $0.contains(where: \.isNumber) }) {
            return Parts("cells", zip(rows[0], rows[1]).map { Part($0, $1, hidden: isSecret($0, $1)) })
        }
        return Parts("cells", rows.joined().enumerated().map { Part("Cell \($0.offset + 1)", $0.element) })
    }

    // MARK: Single values

    private static func email(_ s: String) -> Parts? {
        guard let m = Details.matches(#"^(?:mailto:)?([^@\s<>,;:"]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})$"#, s).first else { return nil }
        return Parts("email", [Part("Before the @", m[1]), Part("Domain", m[2])])
    }

    private static let twoDigitCodes: Set<String> = ["20", "27", "30", "31", "32", "33", "34", "36", "39", "40", "41", "43", "44", "45", "46", "47", "48", "49", "51", "52", "53", "54", "55", "56", "57", "58",
                                                     "60", "61", "62", "63", "64", "65", "66", "81", "82", "84", "86", "90", "91", "92", "93", "94", "95", "98"]

    static func phoneParts(_ s: String) -> [Part]? {
        guard let m = Details.matches(#"^([+(\d][\d\s().\-/\x{2010}-\x{2013}]{5,24}\d)(?:\s*(?:ext\.?|x|#)\s*(\d{1,6}))?$"#, s.trimmed).first else { return nil }
        // "+44 (0)20" means the zero is only for calls inside the country.
        let written = m[1].hasPrefix("+") || m[1].hasPrefix("00") ? m[1].replacingOccurrences(of: "(0)", with: "") : m[1]
        var digits = written.filter { $0.isASCII && $0.isNumber }
        let ext = m[2].isEmpty ? [] : [Part("Extension", m[2])]
        guard written.hasPrefix("+") || written.hasPrefix("00") else {
            // Without a country code only the North American shape is clear.
            guard let us = Details.matches(#"^\(?(\d{3})\)?[\s.-]+\d{3}[\s.-]\d{4}$"#, written).first else { return nil }
            return [Part("Number, digits only", digits)] + ext + [Part("Area code", us[1], extra: true), Part("Number without area code", String(digits.dropFirst(3)), extra: true)]
        }
        if !written.hasPrefix("+") { digits.removeFirst(2) }
        guard (8...15).contains(digits.count), let first = digits.first, first != "0" else { return nil }
        let length = "17".contains(first) ? 1 : twoDigitCodes.contains(String(digits.prefix(2))) ? 2 : 3
        let code = String(digits.prefix(length)), rest = String(digits.dropFirst(length))
        var out = [Part("Country code", "+" + code), Part("Number", rest)] + ext
        if code == "1", rest.count == 10 { out.append(Part("Area code", String(rest.prefix(3)), extra: true)) }
        return out + [Part("Number, no spaces", "+" + digits, extra: true)]
    }
    private static func phone(_ s: String) -> Parts? { phoneParts(s).flatMap { Parts("phone number", $0) } }

    private static func amount(_ s: String) -> Parts? {
        let sign = #"[$€£₹¥₩₽₺₫₴₦฿]|[A-Z]{2}\$|[A-Z]{3}|Rs\.?|kr|zł"#, number = #"-?\d[\d.,' \x{00A0}\x{202F}]*"#
        let before = Details.matches("^(\(sign))\\s?(\(number))$", s).first.map { ($0[1], $0[2]) }
        guard let (currency, raw) = before ?? Details.matches("^(\(number)?)\\s?(\(sign))$", s).first.map({ ($0[2], $0[1]) }) else { return nil }
        // Three capital letters are a currency only if there is one with that name.
        if currency.count == 3, currency.allSatisfy({ $0.isASCII && $0.isUppercase }), !Locale.commonISOCurrencyCodes.contains(currency) { return nil }
        guard let n = plain(raw) else { return nil }
        return Parts("amount", [Part("Currency", currency), Part("Number", n)])
    }

    /// 1,299.00 and 1.299,00 both give 1299.00. Nil for 1.299, which is a different number in different countries.
    static func plain(_ raw: String) -> String? {
        let n = raw.filter { !" '\u{A0}\u{202F}".contains($0) }
        let marks = n.filter { ".,".contains($0) }
        guard let last = marks.last, let at = n.lastIndex(of: last) else { return n }
        let after = n.distance(from: at, to: n.endIndex) - 1
        guard after > 0 else { return nil }
        let digits = { (t: Substring) in String(t.filter { !".,".contains($0) }) }
        if marks.filter({ $0 == last }).count > 1 {
            return Set(marks).count == 1 && after == 3 ? digits(n[...]) : nil
        }
        if marks.count == 1, after == 3 { return last == "," ? digits(n[...]) : nil }
        return digits(n[..<at]) + "." + n[n.index(after: at)...]
    }

    private static func date(_ s: String) -> Parts? {
        // Read as written: a time with a zone must not turn into another hour or day.
        if let m = Details.matches(#"^((\d{4})-(\d\d)-(\d\d))[T ](\d\d:\d\d)(?::\d\d(?:\.\d+)?)?\s?(Z|UTC|GMT|[+-]\d\d:?\d\d)?$"#, s).first, Decode.date(from: s) != nil {
            return Parts("date", [Part("Date", m[1], extra: true), Part("Day", m[4]), Part("Month", m[3]), Part("Year", m[2]), Part("Time", m[5]), Part("Zone", m[6])])
        }
        guard let (d, zoned) = Decode.date(from: s), !zoned else { return nil }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: d)
        guard let y = c.year, let m = c.month, let day = c.day, let h = c.hour, let min = c.minute else { return nil }
        let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
        let timed = s.range(of: #"\d:\d|\d\s*[ap]\.?m\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        return Parts("date", [Part("Date", "\(y)-\(two(m))-\(two(day))", extra: true), Part("Day", two(day)), Part("Month", two(m)), Part("Year", "\(y)"), Part("Time", timed ? "\(two(h)):\(two(min))" : "")])
    }

    // MARK: Addresses and contacts

    /// Names in the languages people are most likely to write an address in.
    private static let countries: [String: String] = {
        var out = ["usa": "US", "u.s.a.": "US", "u.s.": "US", "us": "US", "united states of america": "US", "uk": "GB", "u.k.": "GB", "great britain": "GB", "england": "GB", "scotland": "GB", "wales": "GB", "northern ireland": "GB",
                   "holland": "NL", "the netherlands": "NL", "czech republic": "CZ", "turkey": "TR", "uae": "AE", "south korea": "KR", "korea": "KR"]
        let codes = Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 }
        for l in ["en", "de", "fr", "es", "it", "nl", "pt", "pl"].map(Locale.init(identifier:)) {
            for c in codes { if let n = l.localizedString(forRegionCode: c)?.lowercased(), out[n] == nil { out[n] = c } }
        }
        return out
    }()
    static func countryCode(_ name: String) -> String? { countries[name.trimmed.lowercased()] }

    static func street(_ s: String) -> [Part] {
        var lines = s.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ", ")) }.filter { !$0.isEmpty }
        if lines.count == 1 {
            let pieces = lines[0].components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty }
            // "Via Roma, 12" is one line.
            if pieces.count == 2, pieces[1].range(of: #"^\d+\s?[A-Za-z]?$"#, options: .regularExpression) != nil { return [Part("Line 1", lines[0])] }
            if pieces.count > 1 {
                let half = (pieces.count + 1) / 2
                lines = [pieces[..<half].joined(separator: ", "), pieces[half...].joined(separator: ", ")]
            } else if let m = Details.matches(#"(?i)^(.*\d.*\p{L}.*?)\s+((?:apt|apartment|suite|ste|unit|floor|fl|room|#)\.?\s*[\w-]+)$"#, lines[0]).first { lines = [m[1], m[2]] }
        }
        guard let first = lines.first else { return [] }
        return [Part("Line 1", first), Part("Line 2", lines.dropFirst().joined(separator: ", "))]
    }

    private static func made(_ street: [Part], city: String, state: String, code: String, country: String) -> [Part] {
        (street + [Part("City", city), Part("State", state), Part("Postcode", code), Part("Country", country), Part("Country code", countryCode(country) ?? "", extra: true)]).filter { !$0.value.isEmpty }
    }

    /// Many European addresses put the postcode before the city, which macOS does not read. Needs a street word or a country, or "Order 5, 12345 units" would be one.
    private static func european(_ s: String) -> (parts: [Part], range: NSRange)? {
        let ns = s as NSString
        var pieces: [(text: String, range: NSRange)] = []
        if let re = try? NSRegularExpression(pattern: #"[^,\n\r]+"#) {
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) where !ns.substring(with: m.range).trimmed.isEmpty { pieces.append((ns.substring(with: m.range).trimmed, m.range)) }
        }
        let streetWord = #"(?i)(?:stra(?:ß|ss)e\b|str\.|weg\b|platz\b|allee\b|gasse\b|ufer\b|damm\b|\brue\b|\bavenue\b|\bboulevard\b|\bquai\b|\bchemin\b|\bvia\b|\bviale\b|\bpiazza\b|\bcorso\b|\bcalle\b|\bplaza\b|\bpaseo\b|\brua\b|\bavenida\b|straat\b|laan\b|gracht\b|plein\b|\bul\.|\bulica\b|vej\b|gade\b|gatan\b|vägen\b|gata\b)"#
        for i in pieces.indices.dropFirst() {
            guard let m = Details.matches(#"^(?:[A-Z]{1,2}-)?(\d{4} ?[A-Z]{2}|\d{3} \d{2}|\d{2}-\d{3}|\d{4}-\d{3}|\d{5}|\d{4})\s+(\p{Lu}[\p{L}\s'’./()-]*?(?:\s+Cedex(?:\s\d+)?)?)$"#, pieces[i].text).first else { continue }
            func looksLikeStreet(_ t: String) -> Bool { t.contains(where: \.isNumber) && t.contains(where: \.isLetter) && t.count < 80 && phoneParts(t) == nil && !t.contains("@") }
            var from = i - 1
            // "Calle Mayor, 5" and "Via Roma, 12" have a comma before the number.
            if from > 0, pieces[from].text.range(of: #"^\d+\s?[A-Za-z]?$"#, options: .regularExpression) != nil { from -= 1 }
            else {
                if !looksLikeStreet(pieces[from].text), from > 0, looksLikeStreet(pieces[from - 1].text) { from -= 1 }
                guard looksLikeStreet(pieces[from].text) else { continue }
            }
            let street = pieces[from..<i].map(\.text), country = i + 1 < pieces.count && countryCode(pieces[i + 1].text) != nil ? pieces[i + 1] : nil
            guard country != nil || street.contains(where: { $0.range(of: streetWord, options: .regularExpression) != nil }) else { continue }
            let one = street.count > 1 && street[1].range(of: #"^\d+\s?[A-Za-z]?$"#, options: .regularExpression) != nil ? [street[0] + ", " + street[1]] + street.dropFirst(2) : Array(street)
            return (made(Self.street(one.joined(separator: "\n")), city: m[2], state: "", code: m[1], country: country?.text ?? ""), NSUnionRange(pieces[from].range, country?.range ?? pieces[i].range))
        }
        return nil
    }

    private static func contact(_ s: String) -> Parts? {
        // A longer text is a letter or a page, and looking for names in it is slow and often wrong.
        guard s.count <= 1000 else { return nil }
        let ns = s as NSString, whole = NSRange(location: 0, length: ns.length)
        var used: [NSRange] = [], address: [Part] = [], mails: [Part] = [], phones: [Part] = [], sites: [Part] = []
        func isFree(_ r: NSRange) -> Bool { !used.contains { NSIntersectionRange($0, r).length > 0 } }
        if let found = european(s) { address = found.parts; used.append(found.range) }
        let kinds: NSTextCheckingResult.CheckingType = [.address, .link, .phoneNumber]
        guard let detector = try? NSDataDetector(types: kinds.rawValue) else { return nil }
        let matches = detector.matches(in: s, range: whole)
        for m in matches where m.resultType == .address && address.isEmpty {
            let c = m.addressComponents ?? [:]
            guard let street = c[.street], c[.city] != nil || c[.zip] != nil else { continue }
            address = made(Self.street(street), city: c[.city] ?? "", state: c[.state] ?? "", code: c[.zip] ?? "", country: c[.country] ?? "")
            used.append(m.range)
        }
        for m in matches where m.resultType != .address && isFree(m.range) {
            let v = ns.substring(with: m.range)
            if m.resultType == .phoneNumber {
                let line = ns.substring(with: ns.lineRange(for: m.range)).trimmed.lowercased(), fax = line.hasPrefix("fax") || line.hasPrefix("f:")
                phones.append(Part(fax ? "Fax" : "Phone", v))
                if !fax, let p = phoneParts(v) { phones += p.filter { ["Country code", "Number"].contains($0.name) }.map { Part($0.name == "Number" ? "Phone, rest" : "Phone, country", $0.value, extra: true) } }
            } else if m.url?.scheme == "mailto" { mails.append(Part("Email", v)) } else { sites.append(Part("Website", v)) }
            used.append(m.range)
        }
        guard !used.isEmpty else { return nil }

        // What is left may be a name, a company, or a line that is not known.
        let rest = NSMutableString(string: s)
        for r in used.sorted(by: { $0.location > $1.location }) { rest.replaceCharacters(in: r, with: "\n") }
        let lines = s.split(whereSeparator: \.isNewline).count
        var name: [Part] = [], company: [Part] = [], other: [Part] = []
        let split = CharacterSet.newlines.union(CharacterSet(charactersIn: "|•·;<>\t"))
        for piece in (rest as String).components(separatedBy: split).flatMap({ $0.components(separatedBy: ", ") }) {
            let t = piece.trimmingCharacters(in: CharacterSet(charactersIn: " ,:-–—()\"").union(.whitespaces))
            guard t.count > 1, t.count <= 50 else { continue }
            if t.range(of: #"(?i)^(?:phone|tel|telephone|mobile|mob|cell|office|direct|fax|e-?mail|mail|web|website|site|address|addr|ph|and|or|(?:best|kind|warm|many)?\s*(?:regards|thanks|wishes)|sincerely|cheers|thank you)\.?$"#, options: .regularExpression) != nil { continue }
            if t.range(of: #"(?i)(?:\b(?:inc|ltd|llc|llp|gmbh|corp|corporation|limited|plc|pvt|co|company|bv|sarl|sas|srl|technologies|solutions|labs|studio|studios|group|university)\b\.?|\bAG|\bS\.A\.)$"#, options: .regularExpression) != nil {
                company.append(Part("Company", t))
            } else if name.isEmpty, other.isEmpty, t.range(of: #"^\p{Lu}[\p{L}'’-]*\.?(?:\s+\p{L}[\p{L}'’-]*\.?){1,3}$"#, options: .regularExpression) != nil,
                      t.split(separator: " ").allSatisfy({ $0.first!.isUppercase || ["de", "van", "von", "der", "den", "la", "da", "di", "bin", "al", "el"].contains($0) }) {
                let words = t.split(separator: " ").map(String.init)
                // With three words nobody can say where the last name starts.
                name = words.count == 2 ? [Part("First name", words[0]), Part("Last name", words[1]), Part("Full name", t, extra: true)] : [Part("Name", t)]
            } else if (2...10).contains(lines) { other.append(Part("Other line", t)) }
        }
        let all = name + company + other + mails + phones + sites + address
        let kinds2 = [name, company, mails, phones, sites, address].filter { !$0.isEmpty }.count
        if kinds2 == 1 { return address.isEmpty ? nil : Parts("address", address) }
        return Parts(mails.isEmpty && phones.isEmpty && sites.isEmpty ? "address" : "contact", all)
    }
}
