import EnmaCore
import XCTest

final class VimTests: XCTestCase {
    /// "dw<Esc>" as separate keys.
    private func keys(_ s: String) -> [String] {
        var out: [String] = [], rest = Substring(s)
        while let c = rest.first {
            if c == "<", let m = rest.range(of: #"^<(?:Esc|CR|BS|C-[a-z])>"#, options: .regularExpression) { out.append(String(rest[m])); rest = rest[m.upperBound...] } else { out.append(String(c)); rest.removeFirst() }
        }
        return out
    }
    private func run(_ text: String, _ at: Int, _ typed: String) -> VimEngine {
        var v = VimEngine(text, cursor: at)
        for k in keys(typed) { v.key(k) }
        return v
    }

    /// Gives both editors the same registers, last change and searches.
    private static let first = ["yl", "rR", "/R<CR>", "fz", "\"ayl"]
    private func same(_ text: String, _ at: Int, _ typed: String) -> VimEngine {
        var v = VimEngine("R")
        for k in keys(Self.first.joined()) { v.key(k) }
        v.sync(text, cursor: at); v.forgetChanges()
        for k in keys(typed) { v.key(k) }
        return v
    }
    private func commands(_ text: String, _ at: Int, _ typed: String) -> [String] {
        var v = same(text, at, ""), out: [String] = [], now = ""
        for k in keys(typed) { v.key(k); now += k == "<" ? "<lt>" : k; if v.pending.isEmpty { out.append(now); now = "" } }
        return out + (now.isEmpty ? [] : [now])
    }

    func testEveryday() {
        func check(_ text: String, _ at: Int, _ typed: String, _ want: String, line: UInt = #line) { XCTAssertEqual(run(text, at, typed).text, want, typed, line: line) }
        check("one two three", 4, "ciwTWO<Esc>", "one TWO three")
        check("one two\nthree", 0, "ddp", "three\none two")
        check("say \"hi there\" now", 6, "ci\"bye<Esc>", "say \"bye\" now")
        check("a b c d", 0, "dw..", "d")
        check("a\nb\nc", 0, "Vjd", "c")
        check("foo bar foo", 0, ":%s/foo/x/g<CR>", "x bar x")
        check("one two", 0, "xxu<C-r>u", "ne two")
        check("héllo 👩‍👩‍👧 x", 6, "x", "héllo  x")
    }

    func testRequestsAndClipboard() {
        XCTAssertEqual(run("a", 0, ":w<CR>").request, .save); XCTAssertEqual(run("a", 0, ":q<CR>").request, .close); XCTAssertEqual(run("a", 0, "ZZ").request, .close)
        XCTAssertNil(run("a", 0, ":q<BS><BS>").request)
        var v = VimEngine("one two"), copied = ""
        v.writeClipboard = { copied = $0 }; v.readClipboard = { "NEW" }
        for k in keys("yw") { v.key(k) }
        XCTAssertEqual(copied, "", "only the + register reaches the clipboard")
        for k in keys("\"+yw\"+P") { v.key(k) }
        XCTAssertEqual(copied, "one "); XCTAssertEqual(v.text, "NEWone two")
    }

    /// What is typed by the editor itself is one step for undo and for ".".
    func testTypingOutside() {
        var v = VimEngine("ab")
        v.key("A"); v.sync("ab!!", cursor: 4); v.key("<Esc>")
        XCTAssertEqual(v.cursor, 3)
        v.key("."); XCTAssertEqual(v.text, "ab!!!!")
        v.key("u"); XCTAssertEqual(v.text, "ab!!"); v.key("u"); XCTAssertEqual(v.text, "ab")
        v.sync("changed elsewhere", cursor: 0); v.key("u"); XCTAssertEqual(v.text, "ab")
    }

    /// Random keys, here and in the real editor. Set ENMA_VIM to a number of rounds.
    func testAgainstNeovim() throws {
        let nvim = ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let nvim, let rounds = ProcessInfo.processInfo.environment["ENMA_VIM"].flatMap(Int.init) else { throw XCTSkip("needs Neovim") }
        let texts = ["one two  three\n  four, five.six\n\nseven (eight [nine] ten) eleven\n- item \"quoted text\" end", "alpha\n\n\nbeta gamma\n    delta { a, b }\nlast", "x", "", "  \nfoo bar foo\n\tfoo_bar-baz foo  \nend.", "{\n  one(two, three)\n  'four' five\n}\ntail word", "Été naïve — 日本語 text\nplain Word word"]
        let moves = ["h", "l", "j", "k", "w", "b", "e", "W", "B", "E", "ge", "gE", "0", "^", "$", "gg", "G", "{", "}", "fe", "Fe", "to", "To", ";", ",", "%", "/foo<CR>", "?o<CR>", "n", "N", "*", "#", "2w", "3l", "2j", "2G", "_", "g_", "+", "-", "2e", "2b", "2}", "2fe"]
        let objects = ["iw", "aw", "iW", "aW", "i\"", "a\"", "i(", "a(", "i[", "a[", "i{", "a{", "ip", "ap", "i'", "2aw"]
        let ops = ["d", "c", "y", ">", "<", "gu", "gU", "g~"]
        let simple = ["x", "X", "3x", "D", "dd", "2dd", "yy", "Y", "p", "P", "2p", "J", "3J", "gJ", "~", "4~", "rZ", "2rZ", ">>", "<<", "2>>", "guu", "gUU", "g~~", "u", ".", "3.", "\"ayy", "\"ap", "\"add", "gv<Esc>", "gp", "gP", "r<CR>"]
        let inserts = ["i", "a", "I", "A", "o", "O", "s", "S", "C", "cc", "3i", "2A", "2s", "2cc"]
        var rng = SystemRandomNumberGenerator()
        func pick(_ a: [String]) -> String { a.randomElement(using: &rng)! }
        func command() -> String {
            switch Int.random(in: 0..<10) {
            case 0...2: return pick(moves)
            case 3...4:
                let op = pick(ops), m = pick(Bool.random() ? moves : objects)
                return op + m + (op == "c" ? "new<Esc>" : "")
            case 5...6: return pick(simple)
            case 7: return pick(inserts) + pick(["ab", "x y", "q<BS>r", "l1<CR>l2", ""]) + "<Esc>"
            default:
                let op = pick(["d", "y", "c", "x", "~", "u", "U", ">", "<", "J", "p", "rQ", "o" + "d", "D", "Y", "gJ"])
                return pick(["v", "V"]) + pick(moves.filter { !["*", "#"].contains($0) } + objects) + op + (op == "c" ? "new<Esc>" : "")
            }
        }
        let only = ProcessInfo.processInfo.environment["ENMA_VIM_ONLY"]
        let cases: [[String: Any]] = (0..<rounds).map { _ in
            let t = texts.randomElement()!
            let v = VimEngine(t, cursor: Int.random(in: 0...(t as NSString).length))
            let c = (0..<Int.random(in: 1...4)).map { _ in only ?? command() }
            return ["text": t, "at": v.cursor, "keys": c.map { $0 + "<Esc>" }.joined(), "first": Self.first, "list": commands(t, v.cursor, c.map { $0 + "<Esc>" }.joined()), "shown": c.joined(separator: " ")]
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-vim-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try JSONSerialization.data(withJSONObject: cases).write(to: dir.appendingPathComponent("in.json"))
        // One command at a time, as if typed. Later ones would be dropped after an error, and it answers nothing halfway through one.
        let lua = #"""
        local dir = "\#(dir.path)"
        local ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
        local function rq(...) return vim.rpcrequest(ch, ...) end
        rq("nvim_exec_lua", [==[
          vim.o.autoindent = false; vim.o.shiftwidth = 2; vim.o.tabstop = 2; vim.o.expandtab = true; vim.o.ignorecase = true; vim.o.smartcase = true; vim.o.startofline = true; vim.o.formatoptions = ""; vim.o.swapfile = false
          vim.o.belloff = "all"; vim.o.showmode = false; vim.o.shortmess = "aoOtTWIcCsSF"; vim.o.cmdheight = 8; vim.o.more = false; vim.o.report = 9999; vim.o.timeout = false; vim.o.scroll = 12
          function Setup(text, at)
            vim.cmd("silent! enew!"); vim.o.formatoptions = ""
            vim.fn.setreg("a", "R", "c")
            vim.bo.undolevels = -1; vim.api.nvim_buf_set_lines(0, 0, -1, true, vim.split(text, "\n", { plain = true })); vim.bo.undolevels = 1000
            local n = at
            for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, true)) do
              local len = vim.str_utfindex(l, "utf-16")
              if n <= len then vim.api.nvim_win_set_cursor(0, { i, vim.str_byteindex(l, "utf-16", n) }); return end
              n = n - len - 1
            end
          end
          function Read()
            local p, lines, at = vim.api.nvim_win_get_cursor(0), vim.api.nvim_buf_get_lines(0, 0, -1, true), 0
            for r = 1, p[1] - 1 do at = at + vim.str_utfindex(lines[r], "utf-16") + 1 end
            return { text = table.concat(lines, "\n"), at = at + vim.str_utfindex(lines[p[1]], "utf-16", p[2]) }
          end
        ]==], {})
        local out = {}
        for i, c in ipairs(vim.json.decode(table.concat(vim.fn.readfile(dir .. "/in.json"), "\n"))) do
          rq("nvim_exec_lua", "Setup(...)", { "R", 0 })
          for _, k in ipairs(c.first) do rq("nvim_input", k); rq("nvim_eval", "1") end
          rq("nvim_exec_lua", "Setup(...)", { c.text, c.at })
          for _, k in ipairs(c.list) do
            rq("nvim_input", k)
            local n = 0
            while rq("nvim_get_mode").blocking do
              n = n + 1
              if n == 40 then io.stderr:write("VIMWAITS " .. c.shown .. " after " .. k .. "\n"); rq("nvim_input", "<Esc>") end
              if n > 20 then vim.uv.sleep(1) end
            end
            rq("nvim_eval", "1")
          end
          out[i] = rq("nvim_exec_lua", "return Read()", {})
        end
        vim.fn.writefile({ vim.json.encode(out) }, dir .. "/out.json")
        """#
        try lua.write(to: dir.appendingPathComponent("run.lua"), atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: nvim); p.arguments = ["--headless", "-u", "NONE", "-i", "NONE", "-l", dir.appendingPathComponent("run.lua").path]
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let limit = Date() + 120
        while p.isRunning, Date() < limit { usleep(20_000) }
        if p.isRunning { p.terminate(); XCTFail("Neovim did not finish"); return }
        let real = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("out.json"))) as? [[String: Any]])
        var wrong = 0, places = 0, shown = 0
        for (c, r) in zip(cases, real) {
            let v = same(c["text"] as! String, c["at"] as! Int, c["keys"] as! String), want = r["text"] as! String
            if v.text != want { wrong += 1 } else if v.cursor != r["at"] as! Int { places += 1 } else { continue }
            shown += 1
            if (c["shown"] as! String).split(separator: " ").count <= 2 || shown < 12, shown < 200 { print("VIM \(c["shown"]!) on \((c["text"] as! String).debugDescription) at \(c["at"]!)\n   got  \(v.text.debugDescription) \(v.cursor)\n   want \(want.debugDescription) \(r["at"]!)") }
        }
        print("VIMSUM \(rounds) rounds, text differs \(wrong), cursor differs \(places)")
        XCTAssertLessThan(Double(wrong) / Double(rounds), 0.02)
    }
}
