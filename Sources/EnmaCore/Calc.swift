import Foundation

/// Sums, percentages and unit conversions written the way people write them. Nil for anything it is not sure of.
public enum Calc {
    /// Copied text must look like a sum on purpose. "2026-12-28" and "555-1234" do not.
    public static func answer(_ raw: String, strict: Bool = true) -> String? {
        var s = raw.trimmed
        while s.hasSuffix("=") { s = String(s.dropLast()).trimmed }
        guard !s.isEmpty, s.count <= 200, !s.contains(where: \.isNewline) else { return nil }
        if let c = convert(s) { return c }
        if let m = match(#"^([\d.,]+)\s*%\s*of\s+(.+)$"#, s), let p = Numbers.parse(m[1]), let v = value(m[2]) { return Numbers.format(p * v / 100) }
        if strict, s.range(of: #"^[+(]?\d[\d()]*(\s?[-/.]\s?\(?\d+\)?)+$"#, options: .regularExpression) != nil, !s.contains(" - "), !s.contains(" / ") { return nil }
        guard s.contains(where: { "+-*/×÷^−%".contains($0) }), let v = value(s), Numbers.parse(s) == nil else { return nil }
        return Numbers.format(v)
    }

    private static func match(_ p: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (s as NSString).substring(with: m.range(at: $0)) }
    }

    static func value(_ s: String) -> Decimal? {
        var p = Parser(Array(s.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "**", with: "^").filter { !"$€£₹¥".contains($0) }))
        guard let v = p.sum(), p.atEnd, !v.isNaN else { return nil }
        return v
    }

    private struct Parser {
        let c: [Character]
        var i = 0, depth = 0
        init(_ c: [Character]) { self.c = c }
        var atEnd: Bool { mutating get { skip(); return i == c.count } }
        mutating func skip() { while i < c.count, c[i] == " " { i += 1 } }
        mutating func take(_ set: String) -> Character? { skip(); if i < c.count, set.contains(c[i]) { i += 1; return c[i - 1] }; return nil }

        mutating func sum() -> Decimal? {
            guard var v = product()?.value else { return nil }
            while let op = take("+-") {
                guard let r = product() else { return nil }
                // "200 + 10%" means ten percent of the 200.
                let by = r.percent ? v * r.value : r.value
                v = op == "+" ? v + by : v - by
            }
            return v
        }
        mutating func product() -> (value: Decimal, percent: Bool)? {
            guard var v = power() else { return nil }
            while let op = take("*/") {
                guard let r = power(), op == "*" || r.value != 0 else { return nil }
                v = (op == "*" ? v.value * r.value : v.value / r.value, false)
            }
            return v
        }
        mutating func power() -> (value: Decimal, percent: Bool)? {
            guard let base = unit() else { return nil }
            guard take("^") != nil else { return base }
            guard let e = power()?.value, let n = Int(NSDecimalNumber(decimal: e).stringValue), (0...64).contains(n) else { return nil }
            return ((0..<n).reduce(Decimal(1)) { v, _ in v * base.value }, false)
        }
        mutating func unit() -> (value: Decimal, percent: Bool)? {
            depth += 1; defer { depth -= 1 }
            guard depth < 50 else { return nil }
            if take("-") != nil { return power().map { (-$0.value, $0.percent) } }
            var v: Decimal
            if take("(") != nil {
                guard let inner = sum(), take(")") != nil else { return nil }
                v = inner
            } else {
                skip()
                let start = i
                while i < c.count, c[i].isASCII, c[i].isNumber || c[i] == "." || c[i] == "," { i += 1 }
                guard i > start, let n = Numbers.parse(String(c[start..<i])) else { return nil }
                v = n
            }
            if take("%") != nil { return (v / 100, true) }
            return (v, false)
        }
    }

    // MARK: Units

    private static func convert(_ s: String) -> String? {
        guard let m = match(#"^(-?[\d.,]+)\s*([a-z°µ/]+)\s+(?:in|to|as)\s+([a-z°µ/]+)$"#, s), let n = Numbers.parse(m[1]),
              let from = unit(m[2]), let to = unit(m[3]), type(of: from) == type(of: to) else { return nil }
        let v = to.converter.value(fromBaseUnitValue: from.converter.baseUnitValue(fromValue: NSDecimalNumber(decimal: n).doubleValue))
        guard v.isFinite else { return nil }
        // Six significant figures: more would only show rounding noise.
        let text = String(format: "%.6g", v)
        return (text.contains("e") ? "\(v)" : text) + " " + m[3]
    }
    private static func unit(_ s: String) -> Dimension? { exact[s] ?? units[s.lowercased()] }
    /// Bits and bytes differ only in case.
    private static let exact: [String: Dimension] = ["B": UnitInformationStorage.bytes, "b": UnitInformationStorage.bits, "Mb": UnitInformationStorage.megabits, "Gb": UnitInformationStorage.gigabits, "Kb": UnitInformationStorage.kilobits]
    private static let units: [String: Dimension] = [
        "mm": UnitLength.millimeters, "cm": UnitLength.centimeters, "m": UnitLength.meters, "km": UnitLength.kilometers, "mi": UnitLength.miles, "mile": UnitLength.miles, "miles": UnitLength.miles,
        "ft": UnitLength.feet, "feet": UnitLength.feet, "foot": UnitLength.feet, "inch": UnitLength.inches, "inches": UnitLength.inches, "in": UnitLength.inches, "yd": UnitLength.yards,
        "g": UnitMass.grams, "kg": UnitMass.kilograms, "mg": UnitMass.milligrams, "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "oz": UnitMass.ounces,
        "c": UnitTemperature.celsius, "°c": UnitTemperature.celsius, "f": UnitTemperature.fahrenheit, "°f": UnitTemperature.fahrenheit, "k": UnitTemperature.kelvin,
        "l": UnitVolume.liters, "ml": UnitVolume.milliliters, "gal": UnitVolume.gallons, "cups": UnitVolume.cups, "cup": UnitVolume.cups,
        "ms": milliseconds, "s": UnitDuration.seconds, "sec": UnitDuration.seconds, "min": UnitDuration.minutes, "h": UnitDuration.hours, "hr": UnitDuration.hours, "hours": UnitDuration.hours,
        "minutes": UnitDuration.minutes, "seconds": UnitDuration.seconds, "days": days, "day": days,
        "bytes": UnitInformationStorage.bytes, "kb": UnitInformationStorage.kilobytes, "mb": UnitInformationStorage.megabytes, "gb": UnitInformationStorage.gigabytes, "tb": UnitInformationStorage.terabytes,
        "kib": UnitInformationStorage.kibibytes, "mib": UnitInformationStorage.mebibytes, "gib": UnitInformationStorage.gibibytes,
        "km/h": UnitSpeed.kilometersPerHour, "kmh": UnitSpeed.kilometersPerHour, "mph": UnitSpeed.milesPerHour, "m/s": UnitSpeed.metersPerSecond,
    ]
    private static let days = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
    private static let milliseconds = UnitDuration(symbol: "ms", converter: UnitConverterLinear(coefficient: 0.001))
}
