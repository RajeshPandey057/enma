import Foundation

public enum Numbers {
    /// Reads "1,240.50", "₹1,00,000", "(35)" and similar. Returns nil when the format is
    /// ambiguous, such as "1,5", because a wrong total is worse than no total.
    public static func parse(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var negative = false
        if s.hasPrefix("("), s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("-") || s.hasPrefix("−") { negative.toggle(); s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        s = s.replacingOccurrences(of: #"^(?:[$€£₹¥]|(?:USD|EUR|GBP|INR|Rs\.?))\s*|\s*(?:[$€£₹¥]|USD|EUR|GBP|INR)$"#, with: "", options: .regularExpression)
        guard s.range(of: #"^(?:(?:\d+|\d{1,3}(?:,\d{2,3})*,\d{3})(?:\.\d+)?|\.\d+)$"#, options: .regularExpression) != nil,
              let v = Decimal(string: s.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return negative ? -v : v
    }

    /// Two or more numbers, one per item, or one per line or cell of a single item. Nil if anything else is mixed in.
    public static func values(in texts: [String]) -> [Decimal]? {
        let parts = texts.flatMap { $0.split { $0.isNewline || $0 == "\t" }.map(String.init) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let values = parts.compactMap(parse)
        return values.count >= 2 && values.count == parts.count ? values : nil
    }

    public static func format(_ v: Decimal) -> String {
        var v = v, out = Decimal()
        NSDecimalRound(&out, &v, 10, .plain)
        return NSDecimalNumber(decimal: out).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    public static func results(_ n: [Decimal]) -> [Field] {
        let sum = n.reduce(0, +)
        var out = [Field("Add", format(sum)), Field("Multiply", format(n.reduce(1, *))),
                   Field("Subtract", format(n.dropFirst().reduce(n[0], -)))]
        if n.dropFirst().allSatisfy({ $0 != 0 }) { out.append(Field("Divide", format(n.dropFirst().reduce(n[0], /)))) }
        out.append(Field("Average", format(sum / Decimal(n.count))))
        if n.count > 2 { out.append(Field("Median", format(median(n)))) }
        return out.filter { $0.value != "NaN" }
    }
}
