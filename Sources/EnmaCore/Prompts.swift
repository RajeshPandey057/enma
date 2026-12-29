import Foundation

/// A request the user wrote for the on-device model, kept as "Name: what to do" in the config file.
/// A name that ends with "!" is pasted without being shown first.
public struct SavedPrompt: Equatable, Identifiable, Sendable {
    public let id = UUID()
    public var name: String, instruction: String, direct: Bool
    public init(name: String, instruction: String, direct: Bool = false) { self.name = name; self.instruction = instruction; self.direct = direct }
    public static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.instruction == b.instruction && a.direct == b.direct }

    public init?(_ line: String) {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var name = String(line[..<colon]).trimmed
        let instruction = String(line[line.index(after: colon)...]).trimmed, direct = name.hasSuffix("!")
        if direct { name = String(name.dropLast()).trimmed }
        guard !name.isEmpty, !instruction.isEmpty else { return nil }
        self.init(name: name, instruction: instruction, direct: direct)
    }
    /// Nil while it is still being written.
    public var line: String? {
        func flat(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ").trimmed }
        let n = flat(name.replacingOccurrences(of: ":", with: " ")), i = flat(instruction)
        return n.isEmpty || i.isEmpty ? nil : "\(n)\(direct ? "!" : ""): \(i)"
    }

    public static let starters = [
        SavedPrompt(name: "Slack ready", instruction: "Make this a clear, friendly Slack message. Keep every fact."),
        SavedPrompt(name: "Three lines at most", instruction: "Shorten this to at most three lines. Keep the facts that matter most."),
        SavedPrompt(name: "Bullet list", instruction: "Turn this into a short bullet list."),
        SavedPrompt(name: "Reply politely", instruction: "Write a short, polite reply to this message."),
        SavedPrompt(name: "Median and average", instruction: "Give the median and the average of these numbers in one short line."),
    ]
}

public extension Numbers {
    /// Exact figures to give a language model, which is unreliable at sums. Reads one column or row of cells, with or without a heading.
    static func facts(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let n = values(in: [text]) ?? (lines.contains { $0.contains("\t") } ? nil : values(in: [lines.dropFirst().joined(separator: "\n")])) else { return nil }
        let sum = n.reduce(0, +)
        return "Exact figures, already worked out: count \(n.count), sum \(format(sum)), average \(format(sum / Decimal(n.count))), median \(format(median(n))), smallest \(format(n.min()!)), largest \(format(n.max()!))."
    }
    static func median(_ n: [Decimal]) -> Decimal {
        let s = n.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }
}
