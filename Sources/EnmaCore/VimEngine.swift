import Foundation

/// Vim's normal and visual modes on a plain text, with no UI, so it can be compared key by key with the real one.
/// Positions are UTF-16 offsets. The offset of a line's "\n" is the place just past its last character.
public struct VimEngine {
    public enum Mode: Equatable { case normal, insert, visual, visualLine }
    public enum Request: Equatable { case save, close }
    struct Register { var text = "", lines = false }

    public private(set) var mode = Mode.normal
    public private(set) var cursor = 0
    /// Keys typed so far of a command that is not finished.
    public private(set) var pending: [String] = []
    /// What the window should do, such as after ":q".
    public var request: Request?
    /// For the "+" register.
    public var readClipboard: () -> String = { "" }
    public var writeClipboard: (String) -> Void = { _ in }
    public var text: String { s as String }

    private var s = NSString()
    private var anchor = 0
    private var column = 0, wantsEnd = false
    private var registers: [String: Register] = [:]
    private var past: [(NSString, Int)] = [], future: [(NSString, Int)] = []
    private var find: (key: String, char: String)?, search: (word: String, back: Bool, whole: Bool)?
    /// The last change, for ".": its count and keys, what was typed after it, and the size it covered in visual mode.
    private var last: (count: Int?, keys: [String], typed: String, area: (mode: Mode, lines: Int, length: Int)?)?
    private var inserting: (text: NSString, at: Int, count: Int, changes: Bool)?
    private var repeating = false
    private var lastVisual: (Mode, Int, Int)?

    public init(_ text: String = "", cursor: Int = 0) { s = text as NSString; self.cursor = cursor; settle(); moved() }

    // MARK: Talking to the editor

    /// Takes over what was typed or changed outside, so undo covers that too.
    public mutating func sync(_ text: String, cursor c: Int) {
        if !s.isEqual(to: text) {
            if mode != .insert { remember() }
            s = text as NSString
            if mode != .insert { mode = .normal; pending = [] }
        }
        if c != cursor || mode == .insert { cursor = min(max(0, c), s.length); if mode != .insert { if mode != .normal { mode = .normal }; settle(); moved() } }
    }
    /// For another page, whose past is not this one's.
    public mutating func forgetChanges() { past = []; future = [] }
    /// A selection made with the mouse.
    public mutating func select(_ r: NSRange) {
        guard r.length > 0, NSMaxRange(r) <= s.length else { return }
        mode = .visual; pending = []; anchor = r.location; cursor = before(NSMaxRange(r))
    }
    public var selection: NSRange? {
        guard mode == .visual || mode == .visualLine else { return nil }
        let r = area()
        return NSRange(location: r.start, length: min(r.end, s.length) - r.start)
    }

    /// One key: a character, or a name such as "<Esc>", "<CR>", "<BS>" or "<C-r>".
    public mutating func key(_ k: String) {
        if mode == .insert {
            switch k {
            case "<Esc>": leaveInsert()
            case "<BS>": if cursor > 0 { let b = before(cursor); replace(b, cursor, "") ; cursor = b }
            default: let t = k == "<CR>" ? "\n" : k; replace(cursor, cursor, t); cursor += (t as NSString).length
            }
            return
        }
        if k == "<Esc>" {
            if pending.isEmpty, mode != .normal { endVisual(); settle() }
            pending = []
            return
        }
        if k == "<BS>", isTyping { pending.removeLast(); return }
        pending.append(k)
        var c = Command(keys: pending)
        do {
            try run(&c)
            pending = []
        } catch Stop.unfinished {} catch { pending = [] }
        if mode != .insert { settle() }
    }
    private var isTyping: Bool { pending.first.map { [":", "/", "?"].contains($0) } ?? false }

    // MARK: Places

    private func char(_ i: Int) -> unichar { i < s.length ? s.character(at: i) : 10 }
    private func atEnd(_ i: Int) -> Bool { i >= s.length || s.character(at: i) == 10 }
    private func after(_ i: Int) -> Int { i >= s.length ? i : NSMaxRange(s.rangeOfComposedCharacterSequence(at: i)) }
    private func before(_ i: Int) -> Int { i <= 0 ? 0 : s.rangeOfComposedCharacterSequence(at: i - 1).location }
    private func lineStart(_ i: Int) -> Int {
        let r = s.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: min(i, s.length)))
        return r.location == NSNotFound ? 0 : r.location + 1
    }
    private func lineEnd(_ i: Int) -> Int {
        let r = s.range(of: "\n", range: NSRange(location: min(i, s.length), length: s.length - min(i, s.length)))
        return r.location == NSNotFound ? s.length : r.location
    }
    private func isLastLine(_ i: Int) -> Bool { lineEnd(i) == s.length }
    private func lineNumber(_ i: Int) -> Int { s.substring(to: min(i, s.length)).utf16.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
    private func line(_ n: Int) -> Int { var i = 0; for _ in 0..<max(0, n) { let e = lineEnd(i); if e == s.length { break }; i = e + 1 }; return i }
    private func isBlank(_ i: Int) -> Bool { char(i) == 32 || char(i) == 9 }
    private func firstWord(_ i: Int) -> Int {
        var j = lineStart(i)
        while !atEnd(j), isBlank(j) { j += 1 }
        return atEnd(j) && j > lineStart(i) ? before(j) : j
    }
    private func inIndent(_ i: Int) -> Bool { (lineStart(i)..<max(lineStart(i), i)).allSatisfy(isBlank) }
    /// Normal mode rests on a character, never past the last one of a line.
    private mutating func settle() {
        cursor = min(max(0, cursor), s.length)
        if cursor < s.length { cursor = s.rangeOfComposedCharacterSequence(at: cursor).location }
        if mode != .insert, atEnd(cursor), cursor > lineStart(cursor), mode == .normal { cursor = before(cursor) }
    }
    private mutating func moved() { column = cursor - lineStart(cursor); wantsEnd = false }

    // MARK: Changing the text

    private mutating func remember() {
        guard !repeating else { return }
        past.append((s, cursor)); future = []
        // Each step is a whole copy, so a very long page keeps fewer.
        if past.count > max(10, min(200, 5_000_000 / max(1, s.length))) { past.removeFirst() }
    }
    private mutating func replace(_ a: Int, _ b: Int, _ t: String) { s = s.replacingCharacters(in: NSRange(location: a, length: b - a), with: t) as NSString }
    private func part(_ a: Int, _ b: Int) -> String { s.substring(with: NSRange(location: a, length: max(0, b - a))) }

    private mutating func enterInsert(at i: Int, count: Int = 1, changed: Bool = false) {
        mode = .insert; cursor = i
        inserting = (s, i, count, changed)
    }
    private mutating func leaveInsert() {
        mode = .normal
        if let i = inserting {
            let grown = s.length - i.text.length
            // Only typing in one place can be repeated. Moving around first cannot.
            if grown > 0, i.at + grown <= s.length, s.substring(to: i.at) == i.text.substring(to: i.at), s.substring(from: i.at + grown) == i.text.substring(from: i.at) {
                let typed = part(i.at, i.at + grown)
                if i.count > 1 { let more = String(repeating: typed, count: i.count - 1); replace(i.at + grown, i.at + grown, more); cursor = i.at + grown + (more as NSString).length }
                if !repeating { last?.typed = typed }
            }
            // Going in and straight out again is not a change to undo.
            if !repeating, !i.changes, s.isEqual(to: i.text as String) { _ = past.popLast() }
        }
        inserting = nil
        if cursor > lineStart(cursor) { cursor = before(cursor) }
        moved()
    }

    // MARK: Reading a command

    private enum Stop: Error { case unfinished, invalid }
    private struct Command {
        let keys: [String]
        var i = 0, count: Int? = nil, register = ""
        init(keys: [String]) { self.keys = keys }
        var n: Int { min(count ?? 1, 9999) }
        mutating func next() throws -> String { guard i < keys.count else { throw Stop.unfinished }; i += 1; return keys[i - 1] }
        mutating func number() {
            var digits = ""
            while i < keys.count, keys[i].count == 1, let d = keys[i].first, d.isASCII, d.isNumber, !(digits.isEmpty && d == "0") { digits.append(d); i += 1 }
            if let v = Int(digits.prefix(6)) { count = (count ?? 1) * v }
        }
        /// What was typed up to return.
        mutating func typed() throws -> String { guard let e = keys[i...].firstIndex(of: "<CR>") else { throw Stop.unfinished }; defer { i = e + 1 }; return keys[i..<e].joined() }
    }
    private struct Span { var start: Int, end: Int, lines = false }
    private struct Motion { var to: Int, inclusive = false, lines = false, span: Span? = nil, keepsColumn = false }

    private mutating func run(_ c: inout Command) throws {
        c.number()
        if c.i < c.keys.count, c.keys[c.i] == "\"" { c.i += 1; c.register = try c.next(); c.number() }
        let start = c.i
        let k = try c.next(), visual = mode != .normal
        if visual, try runVisual(k, &c) { return }
        switch k {
        case "d", "c", "y", ">", "<": try operate(k, &c, from: start)
        case "g":
            let g = try c.next()
            switch g {
            case "u", "U", "~": try operate("g" + g, &c, from: start)
            case "J": try join(c.n, spaces: false); note(c, start)
            case "v":
                guard let v = lastVisual else { throw Stop.invalid }
                mode = v.0; anchor = min(v.1, s.length); cursor = min(v.2, s.length)
            case "p", "P": put(c, before: g == "P", staysAfter: true); note(c, start)
            default: c.i = start; try travel(&c)
            }
        case "x", "X", "s", "D", "C", "Y", "S":
            let full = ["x": ["d", "l"], "X": ["d", "h"], "s": ["c", "l"], "D": ["d", "$"], "C": ["c", "$"], "Y": ["y", "$"], "S": ["c", "c"]][k]!
            var d = Command(keys: full)
            d.count = c.count; d.register = c.register; d.i = 1
            try operate(full[0], &d, from: 0)
        case "i", "a", "I", "A", "o", "O":
            remember(); note(c, start)
            switch k {
            case "a": enterInsert(at: atEnd(cursor) ? cursor : after(cursor), count: c.n)
            case "I": var i = lineStart(cursor); while !atEnd(i), isBlank(i) { i += 1 }; enterInsert(at: i, count: c.n)
            case "A": enterInsert(at: lineEnd(cursor), count: c.n)
            case "o": let e = lineEnd(cursor); replace(e, e, "\n"); enterInsert(at: e + 1, changed: true)
            case "O": let b = lineStart(cursor); replace(b, b, "\n"); enterInsert(at: b, changed: true)
            default: enterInsert(at: cursor, count: c.n)
            }
        case "r":
            let t = try c.next(), a = cursor
            var b = a
            for _ in 0..<c.n { guard !atEnd(b) else { throw Stop.invalid }; b = after(b) }
            remember(); note(c, start)
            if t == "<CR>" { replace(a, b, "\n"); cursor = a + 1 } else { replace(a, b, String(repeating: t, count: c.n)); cursor = a + (t as NSString).length * (c.n - 1) }
            moved()
        case "~":
            guard !atEnd(cursor) else { throw Stop.invalid }
            var b = cursor
            for _ in 0..<c.n where !atEnd(b) { b = after(b) }
            remember(); note(c, start)
            let t = Self.flipped(part(cursor, b)); replace(cursor, b, t); cursor += (t as NSString).length
            settle(); moved()
        case "J": try join(max(2, c.n), spaces: true); note(c, start)
        case "p", "P": put(c, before: k == "P"); note(c, start)
        case "v", "V": mode = k == "v" ? .visual : .visualLine; anchor = cursor
        case "u": for _ in 0..<c.n { step(back: true) }
        case "<C-r>": for _ in 0..<c.n { step(back: false) }
        case ".": try again(c.count)
        case ":": try command(c.typed())
        case "Z": let z = try c.next(); guard ["Z", "Q"].contains(z) else { throw Stop.invalid }; request = .close
        default: c.i = start; try travel(&c)
        }
    }
    private mutating func step(back: Bool) {
        guard let was = back ? past.popLast() : future.popLast() else { return }
        if back { future.append((s, cursor)) } else { past.append((s, cursor)) }
        s = was.0; cursor = was.1
        settle(); moved()
    }

    private mutating func note(_ c: Command, _ start: Int, area: (Mode, Int, Int)? = nil) {
        if !repeating { last = (c.count, Array(c.keys[start...]), "", area.map { ($0.0, $0.1, $0.2) }) }
    }
    private mutating func again(_ count: Int?) throws {
        guard let l = last, !repeating else { throw Stop.invalid }
        remember()
        repeating = true
        defer { repeating = false }
        if let a = l.area {
            mode = a.mode; anchor = cursor
            if a.mode == .visualLine || a.lines > 0 { cursor = line(lineNumber(cursor) + a.lines) }
            if a.mode == .visual { let e = lineEnd(cursor); cursor = a.lines > 0 ? min(cursor + a.length, max(cursor, before(e))) : min(cursor + a.length, max(cursor, before(e))) }
        }
        var c = Command(keys: l.keys)
        c.count = count ?? l.count
        if count != nil { last?.count = count }
        // Counts were taken off the front, so they are not read again.
        try run(&c)
        if mode == .insert {
            if !l.typed.isEmpty { replace(cursor, cursor, l.typed); cursor += (l.typed as NSString).length }
            leaveInsert()
        }
    }

    // MARK: Moving

    private mutating func travel(_ c: inout Command) throws {
        let m = try motion(&c, for: nil)
        if let r = m.span {
            guard r.end > r.start || r.lines else { return }
            mode = r.lines ? .visualLine : .visual
            anchor = r.start; cursor = r.lines ? lineStart(r.end) : before(r.end); moved()
            return
        }
        cursor = m.to
        if mode == .normal { settle() }
        if !m.keepsColumn { moved(); if c.keys.last == "$" { wantsEnd = true } }
    }

    /// 0 blank, 1 punctuation, 2 word.
    private func kind(_ i: Int, _ big: Bool) -> Int {
        let u = char(i)
        if u == 32 || u == 9 || u == 10 { return 0 }
        if big { return 1 }
        if u < 128 { return u == 95 || (48...57).contains(u) || (65...90).contains(u) || (97...122).contains(u) ? 2 : 1 }
        guard let x = s.substring(with: s.rangeOfComposedCharacterSequence(at: i)).unicodeScalars.first else { return 1 }
        return CharacterSet.alphanumerics.contains(x) ? 2 : 1
    }
    private func isEmptyLine(_ i: Int) -> Bool { atEnd(i) && lineStart(i) == i }
    /// Steps over one character, line ends included. False at the end of the text. The second value says the line's end was reached or passed.
    private func forward(_ i: inout Int) -> (ok: Bool, edge: Bool) {
        if atEnd(i) { guard i < s.length else { return (false, false) }; i += 1; return (true, true) }
        i = after(i); return (true, atEnd(i))
    }
    private func back(_ i: inout Int) -> Bool { guard i > 0 else { return false }; i = before(i); return true }

    private func nextWord(_ from: Int, _ n: Int, _ big: Bool, operating: Bool) -> Int? {
        var i = from
        for left in (0..<n).reversed() {
            let k = kind(i, big), lastLine = isLastLine(i)
            var r = forward(&i)
            if !r.ok || (r.edge && lastLine) { return operating || i != from ? i : nil }
            if r.edge, operating, left == 0 { return i }
            if k != 0 { while kind(i, big) == k { r = forward(&i); if !r.ok || (r.edge && operating && left == 0) { return i } } }
            while kind(i, big) == 0 {
                if isEmptyLine(i) { break }
                r = forward(&i)
                if !r.ok || (r.edge && lastLine) { return i }
            }
        }
        return i
    }
    private func wordStart(_ from: Int, _ n: Int, _ big: Bool) -> Int? {
        var i = from
        for _ in 0..<n {
            guard back(&i) else { return i == from ? nil : i }
            blanks: do {
                while kind(i, big) == 0 { if isEmptyLine(i) { break blanks }; if !back(&i) { return i } }
                let k = kind(i, big)
                while kind(i, big) == k { if !back(&i) { return i } }
                _ = forward(&i)
            }
        }
        return i
    }
    private func wordEnd(_ from: Int, _ n: Int, _ big: Bool, stays: Bool) -> Int {
        var i = from, stays = stays
        for _ in 0..<n {
            let k = kind(i, big)
            guard forward(&i).ok else { return i }
            if k != 0, kind(i, big) == k {
                while kind(i, big) == k { if !forward(&i).ok { return i } }
            } else if !stays || k == 0 {
                while kind(i, big) == 0 { if !forward(&i).ok { return i } }
                let w = kind(i, big)
                while kind(i, big) == w { if !forward(&i).ok { return i } }
            }
            _ = back(&i)
            stays = false
        }
        return i
    }
    private func previousEnd(_ from: Int, _ n: Int, _ big: Bool) -> Int? {
        var i = from
        for _ in 0..<n {
            let k = kind(i, big)
            guard back(&i) else { return i == from ? nil : i }
            if k != 0 { while kind(i, big) == k { if !back(&i) { return i } } }
            while kind(i, big) == 0 { if isEmptyLine(i) { break }; if !back(&i) { return i } }
        }
        return i
    }
    private func paragraph(_ from: Int, _ n: Int, down: Bool) -> Motion? {
        var i = lineStart(from)
        for left in (0..<n).reversed() {
            var first = true, seen = false
            while true {
                if !isEmptyLine(i) { seen = true } else if !first, seen { break }
                if down ? isLastLine(i) : i == 0 {
                    if left > 0 { return nil }
                    guard down else { return Motion(to: 0) }
                    let e = lineEnd(i)
                    return e > i ? Motion(to: before(e), inclusive: true) : Motion(to: i)
                }
                i = down ? lineEnd(i) + 1 : lineStart(i - 1)
                first = false
            }
        }
        if down, isLastLine(i), !isEmptyLine(i) { return Motion(to: before(lineEnd(i)), inclusive: true) }
        return Motion(to: i)
    }
    private func seek(_ key: String, _ ch: String, _ n: Int, again: Bool) -> Motion? {
        let ahead = key == "f" || key == "t", short = key == "t" || key == "T"
        var i = cursor
        // Repeating "t" would otherwise find the same place for ever.
        if again, short, n == 1 { let j = ahead ? after(i) : before(i); if !atEnd(j), s.substring(with: s.rangeOfComposedCharacterSequence(at: j)) == ch { i = j } }
        for _ in 0..<n {
            repeat {
                if ahead { i = after(i); if atEnd(i) { return nil } } else { if i <= lineStart(cursor) { return nil }; i = before(i) }
            } while s.substring(with: s.rangeOfComposedCharacterSequence(at: i)) != ch
        }
        return Motion(to: short ? (ahead ? before(i) : after(i)) : i, inclusive: ahead)
    }
    private func pair(_ from: Int) -> Int? {
        let open = "([{".utf16.map { $0 }, shut = ")]}".utf16.map { $0 }
        var i = from
        while !atEnd(i), !open.contains(char(i)), !shut.contains(char(i)) { i += 1 }
        guard !atEnd(i) else { return nil }
        let ahead = open.firstIndex(of: char(i)), k = ahead ?? shut.firstIndex(of: char(i))!
        var depth = 0
        while i >= 0, i < s.length {
            if char(i) == open[k] { depth += 1 } else if char(i) == shut[k] { depth -= 1 }
            if depth == 0 { return i }
            i += ahead != nil ? 1 : -1
        }
        return nil
    }
    private func look(_ word: String, back: Bool, whole: Bool, _ n: Int) -> Int? {
        guard !word.isEmpty else { return nil }
        // Capitals count only when some are typed.
        var o: NSString.CompareOptions = word == word.lowercased() || whole ? [.caseInsensitive] : []
        if back { o.insert(.backwards) }
        func fits(_ r: NSRange) -> Bool {
            !whole || ((r.location == 0 || kind(r.location - 1, false) != kind(r.location, false)) && (NSMaxRange(r) == s.length || kind(NSMaxRange(r), false) != kind(NSMaxRange(r) - 1, false)))
        }
        var i = cursor
        for _ in 0..<n {
            var from = back ? i : after(i), wrapped = false
            while true {
                let r = s.range(of: word, options: o, range: back ? NSRange(location: 0, length: max(0, min(s.length, from + (word as NSString).length - 1))) : NSRange(location: min(from, s.length), length: s.length - min(from, s.length)))
                let bad = r.location != NSNotFound && back && r.location >= from
                if r.location != NSNotFound, !bad, fits(r) { i = r.location; break }
                if r.location == NSNotFound { if wrapped { return nil }; wrapped = true; from = back ? s.length + 1 : 0 } else { from = back ? min(from - 1, r.location) : r.location + 1 }
                if back, from < 0 { return nil }
            }
        }
        return i
    }

    private mutating func motion(_ c: inout Command, for op: String?) throws -> Motion {
        c.number()
        let k = try c.next(), n = c.n, visual = mode != .normal
        func need(_ i: Int?) throws -> Int { guard let i else { throw Stop.invalid }; return i }
        switch k {
        case "h", "<BS>", "<Left>":
            guard cursor > lineStart(cursor) else { throw Stop.invalid }
            var i = cursor; for _ in 0..<n where i > lineStart(cursor) { i = before(i) }
            return Motion(to: i)
        case "l", " ", "<Right>":
            guard !atEnd(cursor) else { if op == "c" { return Motion(to: cursor) }; throw Stop.invalid }
            var i = cursor; for _ in 0..<n where !atEnd(i) { i = after(i) }
            if op == nil, !visual, atEnd(i) { i = before(i); if i == cursor { throw Stop.invalid } }
            return Motion(to: i)
        case "j", "k", "<Down>", "<Up>", "+", "-", "<CR>", "<C-d>", "<C-u>", "<C-n>", "<C-p>":
            let down = ["j", "<Down>", "+", "<CR>", "<C-d>", "<C-n>"].contains(k), n = k.hasPrefix("<C-d") || k.hasPrefix("<C-u") ? 12 : n
            var i = lineStart(cursor), went = 0
            while went < n, down ? !isLastLine(i) : i > 0 { i = down ? lineEnd(i) + 1 : lineStart(i - 1); went += 1 }
            guard went > 0 else { throw Stop.invalid }
            if ["+", "-", "<CR>"].contains(k) { return Motion(to: firstWord(i), lines: true) }
            let e = lineEnd(i), end = visual || e == i ? e : before(e)
            return Motion(to: wantsEnd ? end : min(i + column, end), lines: true, keepsColumn: true)
        case "0", "<Home>": return Motion(to: lineStart(cursor))
        case "^": return Motion(to: firstWord(cursor))
        case "_": return Motion(to: firstWord(line(lineNumber(cursor) + n - 1)), lines: true)
        case "|": return Motion(to: min(lineStart(cursor) + n - 1, max(lineStart(cursor), before(lineEnd(cursor)))))
        case "$", "<End>":
            var i = lineStart(cursor); for _ in 1..<max(n, 1) + 0 where !isLastLine(i) { i = lineEnd(i) + 1 }
            let e = lineEnd(i)
            return e == i ? Motion(to: i) : Motion(to: before(e), inclusive: true)
        case "w", "W":
            let big = k == "W"
            if op == "c", kind(cursor, big) != 0 { return Motion(to: wordEnd(cursor, n, big, stays: true), inclusive: true) }
            return Motion(to: try need(nextWord(cursor, n, big, operating: op != nil)))
        case "b", "B": return Motion(to: try need(wordStart(cursor, n, k == "B")))
        case "e", "E": let i = wordEnd(cursor, n, k == "E", stays: false); return Motion(to: i, inclusive: true)
        case "G": return Motion(to: firstWord(c.count.map { line($0 - 1) } ?? s.length), lines: true)
        case "g":
            let g = try c.next()
            switch g {
            case "g": return Motion(to: firstWord(line(n - 1)), lines: true)
            case "e", "E": return Motion(to: try need(previousEnd(cursor, n, g == "E")), inclusive: true)
            case "_": var i = lineEnd(line(lineNumber(cursor) + n - 1)); while i > lineStart(i), isBlank(i - 1) { i = before(i) }; return Motion(to: i > lineStart(i) ? before(i) : i, inclusive: true)
            case "j", "k": c.i -= 1; return try motion(&c, for: op)
            default: throw Stop.invalid
            }
        case "}", "{": guard let m = paragraph(cursor, n, down: k == "}") else { throw Stop.invalid }; return m
        case "f", "F", "t", "T":
            let ch = try c.next(); find = (k, ch)
            guard let m = seek(k, ch, n, again: false) else { throw Stop.invalid }; return m
        case ";", ",":
            guard let f = find else { throw Stop.invalid }
            let other = ["f": "F", "F": "f", "t": "T", "T": "t"][f.key]!
            guard let m = seek(k == ";" ? f.key : other, f.char, n, again: true) else { throw Stop.invalid }; return m
        case "%": return Motion(to: try need(pair(cursor)), inclusive: true)
        case "/", "?":
            let t = try c.typed()
            search = (t.isEmpty ? search?.word ?? "" : t, k == "?", t.isEmpty ? search?.whole ?? false : false)
            return Motion(to: try need(look(search!.word, back: k == "?", whole: search!.whole, n)))
        case "n", "N":
            guard let w = search else { throw Stop.invalid }
            return Motion(to: try need(look(w.word, back: w.back != (k == "N"), whole: w.whole, n)))
        case "*", "#":
            var i = cursor; while !atEnd(i), kind(i, false) != 2 { i = after(i) }
            guard !atEnd(i) else { throw Stop.invalid }
            var a = i; while a > lineStart(i), kind(before(a), false) == 2 { a = before(a) }
            let b = after(wordEnd(i, 1, false, stays: true))
            search = (part(a, b), k == "#", true)
            if k == "#" { cursor = a }
            return Motion(to: try need(look(search!.word, back: k == "#", whole: true, n)))
        case "i", "a":
            guard op != nil || visual else { throw Stop.invalid }
            let o = try c.next()
            guard let r = object(o, around: k == "a", n) else { throw Stop.invalid }
            return Motion(to: r.end, lines: r.lines, span: r)
        default: throw Stop.invalid
        }
    }

    /// Text objects: words, quotes, brackets and paragraphs.
    private func object(_ o: String, around: Bool, _ n: Int) -> Span? {
        switch o {
        case "w", "W":
            let big = o == "W", from = lineStart(cursor)
            guard !isEmptyLine(cursor) else { return Span(start: cursor, end: cursor) }
            func run(_ i: Int) -> Int { let k = kind(i, big); var j = i; while !atEnd(j), kind(j, big) == k { j = after(j) }; return j }
            var a = cursor, b = cursor
            let k = kind(a, big)
            while a > from, kind(before(a), big) == k { a = before(a) }
            for _ in 0..<n {
                guard !atEnd(b) else { return nil }
                let blank = kind(b, big) == 0
                b = run(b)
                if around { if blank { guard !atEnd(b) else { return nil }; b = run(b) } else if !atEnd(b), kind(b, big) == 0 { b = run(b) } else if n == 1 { while a > from, kind(before(a), big) == 0 { a = before(a) }; if a == from, kind(a, big) == 0 { a = lineStart(cursor); while kind(a, big) == 0 { a = after(a) } } } }
            }
            return Span(start: a, end: b)
        case "\"", "'", "`":
            let q = o.utf16.first!, from = lineStart(cursor), to = lineEnd(cursor)
            let all = (from..<to).filter { char($0) == q && ($0 == from || char($0 - 1) != 92) }
            for p in stride(from: 0, to: all.count - 1, by: 2) where all[p + 1] >= cursor {
                guard around else { return Span(start: all[p] + 1, end: all[p + 1]) }
                var a = all[p], b = all[p + 1] + 1
                if isBlank(b), b < to { while b < to, isBlank(b) { b += 1 } } else { while a > from, isBlank(a - 1) { a -= 1 } }
                return Span(start: a, end: b)
            }
            return nil
        case "(", ")", "b", "[", "]", "{", "}", "B", "<", ">":
            let (open, shut): (unichar, unichar) = ["(", ")", "b"].contains(o) ? (40, 41) : ["[", "]"].contains(o) ? (91, 93) : ["<", ">"].contains(o) ? (60, 62) : (123, 125)
            var a = cursor, b = cursor
            for left in (0..<n).reversed() {
                var depth = 0
                a = char(a) == shut && left == n - 1 && a < s.length ? a - 1 : a
                while a >= 0 { if char(a) == shut { depth += 1 } else if char(a) == open, a < s.length { if depth == 0 { break }; depth -= 1 }; a -= 1 }
                // Not inside one: the next one counts, as in newer versions.
                if a < 0, n == 1 { a = cursor; while a < s.length, char(a) != open { a += 1 }; if a == s.length { return nil } }
                guard a >= 0 else { return nil }
                b = a + 1; depth = 0
                while b < s.length { if char(b) == open { depth += 1 } else if char(b) == shut { if depth == 0 { break }; depth -= 1 }; b += 1 }
                guard b < s.length else { return nil }
                if left > 0 { a -= 1 }
            }
            if around { return Span(start: a, end: b + 1) }
            // Brackets on lines of their own keep those lines.
            var from = a + 1, to = b
            if char(from) == 10 { from += 1; if inIndent(to), to > from { to = lineStart(to) - 1; if to >= from { return Span(start: from, end: to, lines: true) } } }
            return from > to ? Span(start: a + 1, end: a + 1) : Span(start: from, end: to)
        case "p":
            func blank(_ i: Int) -> Bool { var j = lineStart(i); while !atEnd(j) { if !isBlank(j) { return false }; j += 1 }; return true }
            var a = lineStart(cursor), b = a
            let k = blank(a)
            while a > 0, blank(a - 1) == k { a = lineStart(a - 1) }
            func skip(_ k: Bool) -> Bool {
                guard b <= s.length, blank(b) == k else { return false }
                while true { let e = lineEnd(b); if e == s.length { b = s.length + 1; return true }; b = e + 1; if blank(b) != k { return true } }
            }
            var w = k
            for _ in 0..<n {
                guard skip(w) else { return nil }
                w.toggle()
                if around { if skip(w) { w.toggle() } else if k { return nil } else { while a > 0, blank(a - 1) { a = lineStart(a - 1) } } }
            }
            return Span(start: a, end: b - 1, lines: true)
        default: return nil
        }
    }

    // MARK: Operators

    private mutating func operate(_ op: String, _ c: inout Command, from start: Int) throws {
        c.number()
        guard c.i < c.keys.count else { throw Stop.unfinished }
        var r: Span, land: Int?
        let was = cursor, own = c.keys[c.i] == String(op.last!) || (op.hasPrefix("g") && c.keys[c.i] == "g" && c.i + 1 < c.keys.count && c.keys[c.i + 1] == String(op.last!))
        if own {
            c.i = c.keys.count
            if c.n > 1, isLastLine(cursor) { throw Stop.invalid }
            var e = lineEnd(cursor); for _ in 1..<max(1, c.n) + 0 where e < s.length { e = lineEnd(e + 1) }
            r = Span(start: lineStart(cursor), end: e, lines: true)
        } else {
            let m = try motion(&c, for: op)
            if m.lines, m.span == nil { land = min(was, m.to) }
            if let span = m.span { r = span } else {
                let a = min(cursor, m.to), b = max(cursor, m.to)
                r = Span(start: a, end: m.inclusive && !m.lines ? after(b) : b, lines: m.lines)
                if m.inclusive, atEnd(b) { r.end = b }
                // Stopping at the start of a line means up to the end of the one before.
                if !m.lines, !m.inclusive, b > a, b == lineStart(b) { if inIndent(a) { r.lines = true }; r.end = b - 1 }
                if op == "d", !r.lines, lineStart(a) != lineStart(b), inIndent(a) { var j = r.end; while !atEnd(j), isBlank(j) { j += 1 }; if atEnd(j) { r.lines = true } }
                if r.lines { r = Span(start: lineStart(a), end: lineEnd(r.end), lines: true) }
            }
        }
        cursor = was
        apply(op, r, c, from: land ?? (!own ? r.start : op == "y" ? was : firstWord(was)))
        if op != "y" { note(c, start) }
    }

    /// `end` is just past the last character, and for whole lines the place of the last line's end.
    private mutating func apply(_ op: String, _ r: Span, _ c: Command, from was: Int, shifts: Int = 1) {
        let body = part(r.start, min(r.end, s.length))
        if op != "y" { remember() }
        switch op {
        case "y":
            store(body, r.lines, c.register, yank: true)
            cursor = r.lines ? (was >= r.start && was <= r.end ? was : r.start) : r.start
        case "d":
            if !r.lines, r.start == r.end { return }
            store(body, r.lines, c.register, yank: false)
            if r.lines {
                if r.end < s.length { replace(r.start, r.end + 1, "") } else { replace(max(0, r.start - 1), s.length, "") }
                cursor = firstWord(min(r.start, s.length))
            } else { replace(r.start, r.end, ""); cursor = r.start }
        case "c":
            if r.lines || r.start != r.end { store(body, r.lines, c.register, yank: false) }
            replace(r.start, min(r.end, s.length), "")
            enterInsert(at: r.start, changed: true)
            return
        case ">", "<":
            let lines = part(lineStart(r.start), lineEnd(max(r.start, r.lines ? r.end : r.end - 1))).components(separatedBy: "\n").map { l -> String in
                if l.isEmpty { return l }
                let blank = l.prefix { $0 == " " || $0 == "\t" }, width = blank.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                return String(repeating: " ", count: max(0, op == ">" ? (width / 2 + shifts) * 2 + width % 2 : ((width + 1) / 2 - shifts) * 2)) + l.dropFirst(blank.count)
            }
            let a = lineStart(r.start)
            replace(a, lineEnd(max(r.start, r.lines ? r.end : r.end - 1)), lines.joined(separator: "\n")); cursor = firstWord(a)
        default:
            replace(r.start, min(r.end, s.length), op == "gu" ? body.lowercased() : op == "gU" ? body.uppercased() : Self.flipped(body))
            cursor = was
        }
        settle(); moved()
    }
    private static func flipped(_ t: String) -> String { t.map { $0.isUppercase ? $0.lowercased() : $0.uppercased() }.joined() }

    private mutating func store(_ t: String, _ lines: Bool, _ name: String, yank: Bool) {
        let r = Register(text: t, lines: lines)
        switch name {
        case "_": return
        case "+", "*": writeClipboard(lines ? t + "\n" : t)
        case let n where n.count == 1 && n != n.lowercased():
            let old = registers[n.lowercased()] ?? Register()
            registers[n.lowercased()] = Register(text: old.text + (lines || old.lines ? "\n" : "") + t, lines: lines || old.lines)
        default: if !name.isEmpty { registers[name] = r }
        }
        registers["\""] = r
        if yank, name.isEmpty { registers["0"] = r }
    }
    private func fetch(_ name: String) -> Register? {
        guard ["+", "*"].contains(name) else { return registers[name.isEmpty ? "\"" : name.lowercased()] }
        let t = readClipboard()
        return t.isEmpty ? nil : t.hasSuffix("\n") ? Register(text: String(t.dropLast()), lines: true) : Register(text: t)
    }

    private mutating func put(_ c: Command, before: Bool, staysAfter: Bool = false) {
        guard let r = fetch(c.register), !r.text.isEmpty || r.lines else { return }
        remember()
        let length = (r.text as NSString).length
        if r.lines {
            let all = Array(repeating: r.text, count: c.n).joined(separator: "\n"), at = before ? lineStart(cursor) : lineEnd(cursor)
            replace(at, at, before ? all + "\n" : "\n" + all)
            let first = before ? at : at + 1
            cursor = staysAfter ? min(s.length, first + (all as NSString).length + 1) : firstWord(first)
        } else {
            let at = before || atEnd(cursor) ? cursor : after(cursor), total = length * c.n
            replace(at, at, String(repeating: r.text, count: c.n))
            cursor = staysAfter ? at + total : r.text.contains("\n") ? at : self.before(at + total)
        }
        settle(); moved()
    }

    private mutating func join(_ n: Int, spaces: Bool) throws {
        guard !isLastLine(cursor) else { if n > 2 { cursor = lineStart(cursor); moved() }; throw Stop.invalid }
        remember()
        for _ in 1..<max(2, n) where !isLastLine(cursor) {
            let e = lineEnd(cursor)
            var b = e + 1
            if spaces { while !atEnd(b), isBlank(b) { b += 1 } }
            let gap = spaces && e > lineStart(cursor) && !atEnd(b) && char(b) != 41 && !isBlank(e - 1)
            replace(e, b, gap ? " " : "")
            cursor = e
        }
        settle(); moved()
    }

    // MARK: Visual mode

    private func area() -> Span {
        let a = min(anchor, cursor), b = max(anchor, cursor)
        return mode == .visualLine ? Span(start: lineStart(a), end: lineEnd(b), lines: true) : Span(start: a, end: b < s.length ? after(b) : b)
    }
    private mutating func endVisual() { lastVisual = (mode, anchor, cursor); mode = .normal; moved() }

    /// False when the key means the same as in normal mode.
    private mutating func runVisual(_ k: String, _ c: inout Command) throws -> Bool {
        var op = k
        if k == "g" {
            guard c.i < c.keys.count else { throw Stop.unfinished }
            guard ["u", "U", "~", "J"].contains(c.keys[c.i]) else { c.i -= 1; try travel(&c); return true }
            op = "g" + (try c.next())
        }
        switch op {
        case "v", "V":
            let new: Mode = k == "v" ? .visual : .visualLine
            if mode == new { endVisual() } else { mode = new }
            return true
        case "o": swap(&anchor, &cursor); moved(); return true
        case ":":
            let t = try c.typed(), r = area()
            endVisual()
            try command(t, lines: (lineNumber(r.start), lineNumber(max(r.start, r.end - (r.lines ? 0 : 1)))))
            return true
        case "d", "x", "<Del>", "X", "D", "y", "Y", "c", "s", "S", "C", "R", ">", "<", "~", "u", "U", "gu", "gU", "g~", "J", "gJ", "p", "P", "r": break
        default: c.i -= 1; try travel(&c); return true
        }
        let with = op == "r" ? try c.next() : ""
        let whole = ["X", "D", "Y", "S", "C", "R"].contains(op)
        if whole { mode = .visualLine }
        var r = area()
        let size = (mode, lineNumber(max(r.start, min(r.end, s.length) - (r.lines ? 0 : 1))) - lineNumber(r.start), 0)
        // For ".": how far the last line reached, or how many characters there were on one line.
        let end = max(anchor, cursor), length = size.1 > 0 ? end - lineStart(end) : end - min(anchor, cursor)
        let wasMode = mode
        endVisual()
        if !r.lines { r.end = min(r.end, s.length) }
        cursor = r.start
        // A selection that ends past the last character takes the line's end with it.
        switch op {
        case "p", "P":
            guard let reg = fetch(c.register) else { return true }
            let body = part(r.start, min(r.end, s.length)), n = c.n
            remember()
            if op == "p" { registers["\""] = Register(text: body, lines: r.lines) }
            let new = Array(repeating: reg.text, count: n).joined(separator: reg.lines ? "\n" : "")
            if r.lines { replace(r.start, min(r.end, s.length), new); cursor = reg.lines ? firstWord(r.start) : r.start + (reg.text.contains("\n") ? 0 : max(0, (new as NSString).length - 1)) }
            else if reg.lines { replace(r.start, r.end, "\n" + new + "\n"); cursor = firstWord(r.start + 1) }
            else { replace(r.start, r.end, new); cursor = reg.text.contains("\n") || new.isEmpty ? r.start : r.start + (new as NSString).length - 1 }
            settle(); moved()
        case "J", "gJ":
            let lines = lineNumber(max(r.start, r.end - (r.lines ? 0 : 1))) - lineNumber(r.start) + 1
            try join(max(2, lines), spaces: op == "J")
        case "r":
            remember()
            replace(r.start, min(r.end, s.length), part(r.start, min(r.end, s.length)).map { $0 == "\n" ? "\n" : with == "<CR>" ? "\n" : with }.joined())
            cursor = r.start; settle(); moved()
        case ">", "<": apply(op, r, c, from: r.start, shifts: c.n)
        default:
            let name = ["x": "d", "<Del>": "d", "X": "d", "D": "d", "Y": "y", "s": "c", "S": "c", "C": "c", "R": "c", "u": "gu", "U": "gU", "~": "g~"][op] ?? op
            apply(name, r, c, from: r.start)
        }
        if !["y", "Y"].contains(op) { note(c, c.keys.count - (op == "r" || k == "g" ? 2 : 1), area: (wasMode, size.1, length)) }
        return true
    }

    // MARK: ":" commands

    private mutating func command(_ typed: String, lines chosen: (Int, Int)? = nil) throws {
        var t = typed.trimmingCharacters(in: .whitespaces)
        let here = lineNumber(cursor), final = lineNumber(s.length)
        var lines = chosen ?? (here, here)
        func place(_ x: String) -> Int? { x == "." ? here : x == "$" ? final : Int(x).map { min(max(0, $0 - 1), final) } }
        var given = chosen != nil
        if t.hasPrefix("%") { lines = (0, final); t.removeFirst(); given = true }
        else if let m = t.range(of: #"^(\d+|[.$])(,(\d+|[.$]))?"#, options: .regularExpression) {
            let ends = t[m].split(separator: ",").compactMap { place(String($0)) }
            lines = (ends[0], ends.last!); t = String(t[m.upperBound...]); given = true
            if t.isEmpty { cursor = firstWord(line(ends.last!)); moved(); return }
        }
        switch t {
        case "w", "w!": request = .save
        case "q", "q!", "wq", "x", "wq!", "qa", "wqa", "xa": request = .close
        case "noh", "nohlsearch", "": break
        case "d", "y":
            let a = line(min(lines.0, lines.1)), b = lineEnd(line(max(lines.0, lines.1)))
            apply(t, Span(start: a, end: b, lines: true), Command(keys: []), from: a)
        default:
            guard t.hasPrefix("s"), t.count > 1, let mark = t.dropFirst().first, !mark.isLetter, !mark.isNumber else { throw Stop.invalid }
            _ = given
            var parts = [""]
            var escaped = false
            for ch in t.dropFirst(2) {
                if escaped { parts[parts.count - 1] += ch == mark ? String(ch) : "\\\(ch)"; escaped = false } else if ch == "\\" { escaped = true } else if ch == mark, parts.count < 3 { parts.append("") } else { parts[parts.count - 1].append(ch) }
            }
            let word = parts[0].isEmpty ? search?.word ?? "" : parts[0], new = parts.count > 1 ? parts[1] : "", flags = parts.count > 2 ? parts[2] : ""
            guard !word.isEmpty else { throw Stop.invalid }
            search = (word, false, false)
            let loose = flags.contains("i") || (word == word.lowercased() && !flags.contains("I"))
            var changed: Int?
            let from = min(lines.0, lines.1)
            let all = text.components(separatedBy: "\n").enumerated().map { n, l -> String in
                guard (from...max(lines.0, lines.1)).contains(n), let r = l.range(of: word, options: loose ? .caseInsensitive : []) else { return l }
                changed = n
                return flags.contains("g") ? l.replacingOccurrences(of: word, with: new, options: loose ? .caseInsensitive : []) : l.replacingCharacters(in: r, with: new)
            }
            guard let changed else { throw Stop.invalid }
            remember()
            s = all.joined(separator: "\n") as NSString
            cursor = firstWord(line(changed)); moved()
        }
    }
}
