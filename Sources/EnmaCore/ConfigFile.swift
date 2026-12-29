import Foundation

/// "key = value" lines with "#" comments. Edits keep the user's comments, order and spacing.
public struct ConfigFile: Equatable {
    public private(set) var lines: [String]

    public init(_ text: String) {
        lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
    }
    public var text: String { lines.joined(separator: "\n") + "\n" }

    /// Line numbers count from 1.
    public var entries: [(key: String, value: String, line: Int)] {
        lines.enumerated().compactMap { i, l in Self.parse(l).map { ($0.key, $0.value, i + 1) } }
    }
    /// Lines that are neither settings, comments nor blank.
    public var malformed: [Int] {
        lines.enumerated().filter { _, l in let t = l.trimmed; return !t.isEmpty && !t.hasPrefix("#") && Self.parse(l) == nil }.map { $0.offset + 1 }
    }

    /// The last one wins, as in most config files.
    public func value(_ key: String) -> String? { entries.last { $0.key == key }?.value }
    public func values(_ key: String) -> [String] { entries.filter { $0.key == key }.map(\.value) }

    public mutating func set(_ key: String, _ value: String) {
        if let e = entries.last(where: { $0.key == key }) { if e.value != value { lines[e.line - 1] = "\(key) = \(value)" } } else { insert("\(key) = \(value)", near: key) }
    }

    /// For keys that may repeat.
    public mutating func set(_ key: String, all values: [String]) {
        guard self.values(key) != values else { return }
        let old = entries.filter { $0.key == key }.map { $0.line - 1 }
        for (i, line) in old.enumerated().reversed() where i >= values.count { lines.remove(at: line) }
        for (line, v) in zip(old, values) { lines[line] = "\(key) = \(v)" }
        var at = zip(old, values).map(\.0).last.map { $0 + 1 }
        for v in values.dropFirst(old.count) {
            if let i = at { lines.insert("\(key) = \(v)", at: i); at = i + 1 } else { insert("\(key) = \(v)", near: key); at = entries.last { $0.key == key }?.line }
        }
    }

    /// Below the commented example for the same key if there is one.
    private mutating func insert(_ line: String, near key: String) {
        let example = lines.lastIndex { $0.hasPrefix("#") && Self.parse(String($0.drop { $0 == "#" }))?.key == key }
        lines.insert(line, at: example.map { $0 + 1 } ?? lines.count)
    }

    private static func parse(_ line: String) -> (key: String, value: String)? {
        let t = line.trimmed
        guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { return nil }
        let key = String(t[..<eq]).trimmed
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { return nil }
        var value = String(t[t.index(after: eq)...]).trimmed
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        return (key, value)
    }
}
