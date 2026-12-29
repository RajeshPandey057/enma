import Foundation

/// Works out a change from one or two examples and applies it to other lines. Plain rules, no model, so the same example always gives the same result.
public struct Example: Equatable {
    enum Place: Equatable {
        case start(Int), end(Int)
        func index(_ n: Int) -> Int? { let i = switch self { case .start(let k): k; case .end(let k): n - 1 - k }; return (0..<n).contains(i) ? i : nil }
    }
    enum Letters: CaseIterable { case same, upper, lower, capital, initial, upperInitial
        func apply(_ s: String) -> String {
            switch self {
            case .same: s
            case .upper: s.uppercased()
            case .lower: s.lowercased()
            case .capital: s.prefix(1).uppercased() + s.dropFirst().lowercased()
            case .initial: String(s.prefix(1))
            case .upperInitial: s.prefix(1).uppercased()
            }
        }
        var cost: Double { switch self { case .same: 0; case .upper, .lower, .capital: 1; case .initial, .upperInitial: 4 } }
    }
    enum Part: Equatable { case text(String), copy(Place, Place, Letters) }
    let parts: [Part]

    /// Words, numbers, runs of space, and single marks.
    static func pieces(_ s: String) -> [String] { Details.matches(#"\p{L}[\p{L}\p{M}]*|\p{N}+|\s+|[\s\S]"#, s).map { $0[0] } }

    /// Nil when some example cannot be reached the same way as the first.
    public static func learn(_ examples: [(from: String, to: String)]) -> Example? {
        guard let first = examples.first(where: { $0.to.count <= 200 && pieces($0.from).count <= 40 }) else { return nil }
        return candidates(first.from, first.to).first { e in examples.allSatisfy { e.apply($0.from) == $0.to } }
    }

    public func apply(_ s: String) -> String? {
        let p = Self.pieces(s)
        var out = ""
        for part in parts {
            switch part {
            case .text(let t): out += t
            case .copy(let a, let b, let letters):
                guard let i = a.index(p.count), let j = b.index(p.count), i <= j else { return nil }
                out += letters.apply(p[i...j].joined())
            }
        }
        return out
    }

    /// One step towards the output, linked to the step before it, so that trying many ways copies nothing.
    private final class Step {
        let cost: Double, part: Part?, before: Step?
        init(_ cost: Double, _ part: Part? = nil, _ before: Step? = nil) { self.cost = cost; self.part = part; self.before = before }
        var parts: [Part] {
            var out: [Part] = [], at: Step? = self
            while let s = at {
                if case .text(let new)? = s.part, case .text(let later)? = out.last { out[out.count - 1] = .text(new + later) } else if let p = s.part { out.append(p) }
                at = s.before
            }
            return out.reversed()
        }
    }

    /// Ways to build the output from the input, the simplest first.
    private static func candidates(_ from: String, _ to: String) -> [Example] {
        let p = pieces(from), out = Array(to), n = p.count
        guard !out.isEmpty else { return [] }
        var stretches: [Character: [(text: [Character], part: Part, cost: Double)]] = [:]
        for i in 0..<n {
            for j in i..<n {
                let joined = p[i...j].joined()
                guard joined.count <= out.count || i == j else { break }
                // A copied space or mark is no better than a typed one.
                let bare = !joined.contains { $0.isLetter || $0.isNumber }
                for l in Letters.allCases where l == .same || (l.apply(joined) != joined && (i == j || l == .upper || l == .lower)) {
                    let t = Array(l.apply(joined))
                    guard let c = t.first, t.count <= out.count else { continue }
                    for (a, b, extra) in [(Place.start(i), Place.start(j), 0.0), (.end(n - 1 - i), .end(n - 1 - j), 0.1), (.start(i), .end(n - 1 - j), i == 0 && j == n - 1 ? -0.1 : 0.2)] {
                        stretches[c, default: []].append((t, .copy(a, b, l), 3 + l.cost + extra + (bare ? 3 : 0)))
                    }
                }
            }
        }
        var best = [[Step]](repeating: [], count: out.count + 1)
        best[0] = [Step(0)]
        for at in 0..<out.count {
            let steps = best[at].sorted { $0.cost < $1.cost }.prefix(40)
            best[at] = []
            guard !steps.isEmpty else { continue }
            var moves = [at + 1: [(Part.text(String(out[at])), out[at].isLetter || out[at].isNumber ? 8.0 : 2.0)]]
            for s in stretches[out[at]] ?? [] where at + s.text.count <= out.count && out[at..<(at + s.text.count)].elementsEqual(s.text) { moves[at + s.text.count, default: []].append((s.part, s.cost)) }
            for (end, ways) in moves {
                for (part, cost) in ways.sorted(by: { $0.1 < $1.1 }).prefix(12) { for s in steps { best[end].append(Step(s.cost + cost, part, s)) } }
            }
        }
        return best[out.count].sorted { $0.cost < $1.cost }.prefix(400).map { Example(parts: $0.parts) }
    }
}
