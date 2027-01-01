import AppKit
import AVFoundation
import EnmaCore
import XCTest
@testable import Enma

@MainActor final class AppTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-tests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func parts() throws -> (Preferences, HistoryStore, Paster) {
        let store = try HistoryStore(directory: dir.appendingPathComponent("h"), vault: Vault(key: .init(size: .bits256)))
        let prefs = Preferences(url: dir.appendingPathComponent("config"))
        prefs.smartPaste = false
        return (prefs, store, Paster(store: store, monitor: ClipboardMonitor(store: store, prefs: prefs), prefs: prefs))
    }

    func testScratchpadFile() throws {
        let (prefs, store, paster) = try parts()
        let pad = Scratchpad(prefs: prefs, paster: paster, folder: dir), file = dir.appendingPathComponent("Scratchpad.md")
        func onDisk() -> String? { try? String(contentsOf: file, encoding: .utf8) }
        func add(_ s: String, secret: Bool = false, page: String? = nil) {
            var i = ClipItem(kind: .text, title: s, text: s, sensitive: secret)
            i.page = page
            store.add(i, payload: ClipReader.text(s)); pad.add([store.items[0]], store: store)
        }
        add("one"); add("two", page: "https://a.com/x")
        XCTAssertEqual(onDisk(), "one\n\ntwo\n\n[a.com](https://a.com/x)\n")
        add("hunter2-Xy9!", secret: true)
        XCTAssertFalse(onDisk()!.contains("hunter2"))
        // Changed by another app while nothing is unsaved: taken over.
        try "outside\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        pad.load(); XCTAssertEqual(pad.text, "outside\n")
        // Changed on both sides: both kept.
        pad.edited("mine\n")
        try "theirs\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(9)], ofItemAtPath: file.path)
        pad.save(); XCTAssertEqual(onDisk(), "mine\n")
        let other = try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.contains("other copy") }
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(XCTUnwrap(other)), encoding: .utf8), "theirs\n")
        // Moved in the settings: the old page is saved where it was and the new one is opened.
        pad.edited("last words\n")
        try "elsewhere".write(to: dir.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)
        prefs.scratchpadFile = dir.appendingPathComponent("b.md").path
        pad.save(); pad.load()
        XCTAssertEqual(onDisk(), "last words\n"); XCTAssertEqual(pad.text, "elsewhere")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("b.md"), encoding: .utf8), "elsewhere")
    }

    /// Letting go of ⌥ pastes the copy itself, whatever app is in front. Anything else has to be asked for.
    func testPasteIsExactUnlessAsked() throws {
        let (prefs, store, paster) = try parts()
        XCTAssertFalse(prefs.smartPaste)
        func item(_ s: String, _ k: ClipKind = .text, _ p: ClipPayload? = nil, paths: [String] = []) -> ClipItem {
            store.add(ClipItem(kind: k, title: s, text: s, filePaths: paths), payload: p ?? ClipReader.text(s)); return store.items[0]
        }
        let key = "ghp_" + String(repeating: "a1", count: 18)
        let rich = ClipPayload(items: [[PasteType.text: Data("bold".utf8), PasteType.html: Data("<b>bold</b>".utf8)]])
        let all = [item("$ echo hi\n"), item("# Plan\n\nShip **today**\n\n- one"), item("let a = 1\nlet b = 2", .code), item("a,b\n1,2\n3,4"), item("TOKEN \(key)"), item("bold", .text, rich)]
        for d in [Destination.terminal, .chat, .document, .markdown, .spreadsheet, .agent, .claude, .codex, .other] {
            paster.testDestination = d
            for i in all { XCTAssertEqual(paster.parts([i], fitted: false, hidingKeys: i.id != all[4].id), [store.payload(for: i.id)!], "\(d) \(i.title)") }
            XCTAssertEqual(paster.parts([all[0], all[2]], fitted: false, hidingKeys: false), [ClipReader.text("$ echo hi\n\nlet a = 1\nlet b = 2")])
        }
        paster.testDestination = .terminal
        XCTAssertEqual(paster.parts([all[0]], fitted: true, hidingKeys: false)?.first?.string, "echo hi")
        XCTAssertEqual(paster.parts([all[4]], fitted: false, hidingKeys: true)?.first?.string, "TOKEN [GitHub token removed]")
        // A key copied by itself is what the user wants to paste, and so is a masked item.
        let alone = item(key + "\n"); XCTAssertEqual(paster.parts([alone], fitted: false, hidingKeys: true), [ClipReader.text(key + "\n")])
        let masked = ClipItem(kind: .text, title: "x", text: "TOKEN \(key)", sensitive: true); store.add(masked, payload: ClipReader.text("a TOKEN \(key)"))
        XCTAssertEqual(paster.parts([store.items[0]], fitted: true, hidingKeys: true)?.first?.string, "a TOKEN \(key)")
        XCTAssertEqual(paster.parts([all[0], all[4]], fitted: false, hidingKeys: true)?.first?.string, "$ echo hi\n\nTOKEN [GitHub token removed]")
        XCTAssertTrue(prefs.leaveOutKeys)
        let file = item("a b.txt", .file, ClipPayload(items: [[PasteType.fileURL: Data("file:///tmp/a%20b.txt".utf8)]]), paths: ["/tmp/a b.txt"])
        XCTAssertEqual(paster.parts([file], fitted: false, hidingKeys: false)?.first?.string, "/tmp/a b.txt")
        XCTAssertEqual(paster.parts([file], fitted: true, hidingKeys: false)?.first?.string, "'/tmp/a b.txt'")
    }

    func testShellCommand() async {
        func run(_ c: String, _ input: String = "b\na\n", timeout: TimeInterval = 20) async -> ShellCommand.Result { await ShellCommand().run(c, input: input, in: nil, timeout: timeout) }
        var r = await run("sort"); XCTAssertEqual(r.text, "a\nb"); XCTAssertNil(r.problem)
        // Far more than a pipe holds, both ways.
        let big = String(repeating: "x", count: 900_000); r = await run("cat", big); XCTAssertEqual(r.text, big)
        // Input that nobody reads.
        r = await run("echo done", big); XCTAssertEqual(r.text, "done")
        r = await run("echo bad >&2; exit 3"); XCTAssertEqual(r.status, 3); XCTAssertEqual(r.problem, "bad")
        r = await ShellCommand().run("printf '%s|' \"$@\"", input: "", paths: ["/a b", "$(touch x);'"], in: nil); XCTAssertEqual(r.text, "/a b|$(touch x);'|")
        r = await run("printf '\\377\\376'"); XCTAssertNil(r.text); XCTAssertNotNil(r.problem)
        r = await run("yes"); XCTAssertTrue(r.cut)
        let t = Date(); r = await run("sleep 60 | cat; echo no", timeout: 1); XCTAssertTrue(r.timedOut); XCTAssertLessThan(Date().timeIntervalSince(t), 5)
        try? await Task.sleep(for: .milliseconds(300))
        let left = await runTool("/usr/bin/pgrep", ["-P", "\(getpid())"]) ?? ""
        XCTAssertEqual(left.trimmingCharacters(in: .whitespacesAndNewlines), "", "nothing keeps running")
    }

    /// Runs every ready-made command whose program is on this Mac, on a sample it is offered for.
    func testRecipesRun() async throws {
        let cert = await runTool("/bin/sh", ["-c", "openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -subj /CN=sample -days 9 2>/dev/null"]) ?? ""
        func made(_ n: String, _ d: Data) throws -> String { let u = dir.appendingPathComponent(n); try d.write(to: u); return u.path }
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
        let label = NSTextField(labelWithString: "Hello PDF"); label.frame = NSRect(x: 0, y: 0, width: 200, height: 40)
        let wav = Data("RIFF".utf8) + Data([0x2C, 0, 0, 0]) + Data("WAVEfmt ".utf8) + Data([16, 0, 0, 0, 1, 0, 1, 0, 0x40, 0x1F, 0, 0, 0x80, 0x3E, 0, 0, 2, 0, 16, 0]) + Data("data".utf8) + Data([8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let files: [Recipe.Need: String] = [.files: try made("it's $(a) b.swift", Data("let a = 1\n".utf8)), .image: try made("a b.png", png), .pdf: try made("a b.pdf", label.dataWithPDF(inside: label.bounds)), .media: try made("a b.wav", wav), .document: try made("a b.html", Data("<p>Hello <b>there</b></p>".utf8))]
        let plist = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>a</key><string>b</string></dict></plist>"
        let texts: [Recipe.Need: (String, String?)] = [.any: ("Héllo there & you", nil), .lines: ("b x\na y\n\nb x", nil), .links: ("see https://a.com/x and (https://b.com)", nil), .json: ("[{\"b\":1,\"a\":\"x\"}]", nil), .yaml: ("a: 1\nb:\n  - 2\n", nil), .csv: ("a,b\n1,2\n3,4\n", nil), .xml: (plist, nil),
            .html: ("<p>Hé <a href=\"https://a.com\">there</a></p>", nil), .markdown: ("# Hi\n\n- one\n- **two**\n", nil), .python: ("import os\ndef f(a):\n  return  a;\n", "python"), .javascript: ("const a = {b:1};\nexport default a;\nfunction c() { return a; }", "typescript"),
            .shell: ("#!/bin/sh\nif [ $1 = a ]; then\necho $1;\nfi\n", "shellscript"), .certificate: (cert, nil), .url: ("https://github.com", nil), .domain: ("github.com", nil)]
        await CommandTools.shared.refresh()
        let online = ProcessInfo.processInfo.environment["ENMA_ONLINE"] != nil
        var ran = 0, absent: [String] = []
        for r in Recipe.all {
            for need in r.needs {
                let paths = files[need].map { [$0] } ?? [], (text, language) = texts[need] ?? ("", nil)
                XCTAssertTrue(Recipe.needs(of: text, language: language, paths: paths).contains(need), "\(need) is not recognised")
                if !CommandTools.shared.has(r) { absent.append(r.tool); continue }
                if r.network, !online { continue }
                let out = await ShellCommand().run(r.command, input: paths.first ?? text, paths: paths, in: dir.path), shown = out.text ?? ""
                ran += 1
                // A checker ends with a code when it finds something, which is its job.
                if shown.isEmpty || (out.status != 0 && !r.title.hasPrefix("Check")) { XCTFail("\(r.title): \(out.status) \(out.problem ?? "empty")") }
                if shown.contains("\u{1B}[") { XCTFail("\(r.title) prints colour codes") }
                if ProcessInfo.processInfo.environment["ENMA_SHOW"] != nil { print("## \(r.title): \(shown.prefix(160).replacingOccurrences(of: "\n", with: " ⏎ "))") }
            }
        }
        print("ready-made commands run: \(ran) of \(Recipe.all.count), not installed: \(Set(absent).sorted())")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, files.count, "nothing was written")
    }

    /// A stand-in for Homebrew, so the test installs nothing.
    private func tools(_ script: String) throws -> CommandTools {
        let brew = dir.appendingPathComponent("brew")
        try Data(("#!/bin/sh\n" + script).utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
        return CommandTools { brew }
    }

    func testInstalling() async throws {
        let log = dir.appendingPathComponent("log").path
        let t = try tools("echo \"$* ask=$HOMEBREW_NO_ASK\" >> '\(log)'\necho 'Fetching it'\nsleep 0.3\n[ \"$3\" = yq ] && { echo 'Error: no bottle' >&2; exit 1; }\nexit 0\n")
        XCTAssertTrue(CommandTools.all.contains { $0.brew == "miller" && $0.tools == ["mlr"] })
        var ended: [String] = []
        t.install(["jq", "yq", "rm -rf"]) { ended.append($0 ? "ok" : "failed") }
        t.install(["jq"]) { ended.append("twice \($0)") }
        XCTAssertEqual(t.states["yq"], .waiting, "one at a time")
        for _ in 0..<600 where ended.count < 3 || t.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(ended, ["ok", "twice true", "failed"])
        XCTAssertEqual(t.states["yq"], .failed("Error: no bottle")); XCTAssertNil(t.states["jq"])
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "install --formula jq ask=1\ninstall --formula yq ask=1\n", "only known names, and each once")

        XCTAssertTrue(t.looked, "a finished install looks again")
        // Nothing is installed until the user presses return on the question.
        let p = PipeModel(input: "b\na", folder: nil, tools: t)
        p.choose(.init(title: "Sort", command: "sort", note: "", missing: "gron"))
        XCTAssertEqual(p.offer, "gron"); XCTAssertFalse(t.isBusy); XCTAssertNil(p.output)
        p.enter()
        for _ in 0..<600 where p.output == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(p.offer); XCTAssertEqual(p.output, "a\nb", "it runs once the program is there")
        // Writing something else drops the question.
        p.choose(.init(title: "Sort", command: "sort", note: "", missing: "gron")); p.command = "cat"
        XCTAssertNil(p.offer)

        // Without Homebrew, a command that cannot run is not shown.
        let none = CommandTools { nil }
        await none.refresh()
        XCTAssertFalse(PipeModel(input: "a: 1\nb: 2\n", folder: nil, tools: none).choices.contains { $0.missing != nil })
        XCTAssertTrue(PipeModel(input: "a: 1\nb: 2\n", folder: nil, tools: t).choices.contains { $0.missing == "yq" })
        var refused = false
        none.install(["jq"]) { refused = !$0 }
        XCTAssertTrue(refused); XCTAssertFalse(none.isBusy)
    }

    func testShortcutResults() {
        XCTAssertNil(Shortcuts.payload(Data())); XCTAssertNil(Shortcuts.payload(Data(" \n".utf8)))
        XCTAssertEqual(Shortcuts.payload(Data("hi".utf8))?.string, "hi")
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
        XCTAssertNotNil(Shortcuts.payload(png)); XCTAssertNil(Shortcuts.payload(Data([0xFF, 0xFE, 0x00, 0x81])))
    }

    func testStarterShortcut() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["ENMA_ONLINE"] == nil, "signing uses the internet")
        let u = await Shortcuts.signedStarter()
        XCTAssertGreaterThan(try Data(contentsOf: XCTUnwrap(u)).count, 1000)
    }

    /// Speed with a full history. Use a release build: swift test -c release -Xswiftc -enable-testing
    func testSpeed() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["ENMA_SPEED"] == nil, "opens the ring on screen")
        let folder = dir.appendingPathComponent("full"), vault = Vault(key: .init(size: .bits256))
        let filling = try HistoryStore(directory: folder, vault: vault)
        let line = "The review moves to Thursday, see https://example.com/a?b=1 and call greet(name) at 3pm. "
        for i in 0..<500 {
            let s = "\(i) " + String(repeating: line, count: i % 10 == 0 ? 400 : 1 + i % 8)
            filling.add(ClipItem(kind: .text, title: String(s.prefix(80)), text: s), payload: ClipReader.text(s))
        }
        filling.flush()
        func ms(_ n: Int = 1, _ body: () throws -> Void) rethrows -> String { let t = CACurrentMediaTime(); for _ in 0..<n { try body() }; return String(format: "%.2f ms", (CACurrentMediaTime() - t) * 1000 / Double(n)) }
        var store = filling
        print("SPEED load 500:", try ms { store = try HistoryStore(directory: folder, vault: vault) })
        let prefs = Preferences(url: dir.appendingPathComponent("config")), paster = Paster(store: store, monitor: ClipboardMonitor(store: store, prefs: prefs), prefs: prefs)
        let ring = RingController(store: store, snippets: SnippetStore(file: SnippetFile(directory: folder, vault: vault)), monitor: ClipboardMonitor(store: store, prefs: prefs), paster: paster, queue: CursorQueue(paster: paster), prefs: prefs, pad: Scratchpad(prefs: prefs, paster: paster, folder: dir))
        func draw() { NSApp?.windows.forEach { $0.displayIfNeeded() }; CATransaction.flush() }
        _ = NSApplication.shared
        print("SPEED warm, while idle:", ms { ring.warm() })
        try await Task.sleep(for: .milliseconds(300))
        for name in ["first open", "second open", "third open"] {
            print("SPEED \(name):", ms { ring.send(.trigger(reverse: false)) }, "then drawn", ms { draw() })
            try await Task.sleep(for: .milliseconds(200))
            print("SPEED   move:", ms(12) { ring.send(.next); draw() })
            ring.send(.togglePreview); try await Task.sleep(for: .milliseconds(200))
            print("SPEED   move with preview:", ms(12) { ring.send(.next); draw() })
            print("SPEED   search:", ms { ring.send(.setQuery("thursday 49")); draw() })
            ring.send(.cancel); ring.send(.cancel); ring.send(.cancel)
            XCTAssertFalse(ring.isOpen)
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func testCopyWrittenInTwoSteps() throws {
        let (prefs, store, _) = try parts(), pb = NSPasteboard(name: .init("enma-test-\(UUID())"))
        defer { pb.releaseGlobally() }
        let m = ClipboardMonitor(store: store, prefs: prefs, pasteboard: pb)
        m.patience = 5
        pb.clearContents(); m.poll(); m.poll()
        XCTAssertTrue(store.items.isEmpty)
        pb.setString("late", forType: .string); m.poll(); m.poll()
        XCTAssertEqual(store.items.map(\.text), ["late"])
    }

    /// Hands the text over late, like a phone does.
    private final class Slow: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(_ pb: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            Thread.sleep(forTimeInterval: 0.3); item.setString("from the phone", forType: type)
        }
    }

    func testCopyFromAnotherDevice() async throws {
        let (prefs, store, _) = try parts(), pb = NSPasteboard(name: .init("enma-remote-\(UUID())"))
        defer { pb.releaseGlobally() }
        let m = ClipboardMonitor(store: store, prefs: prefs, pasteboard: pb), item = NSPasteboardItem(), slow = Slow()
        item.setData(Data(), forType: .init(PasteType.remote)); item.setDataProvider(slow, forTypes: [.string])
        pb.clearContents(); pb.writeObjects([item])
        let start = CACurrentMediaTime(); m.poll(); m.poll()
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.25)
        for _ in 0..<40 where store.items.isEmpty { try await Task.sleep(for: .milliseconds(50)); m.poll() }
        XCTAssertEqual(store.items.map(\.text), ["from the phone"]); XCTAssertEqual(store.items.first?.sourceName, "Another device")

        // Announced, but the phone never answers: tried a few times, then left alone.
        let silent = NSPasteboardItem(); silent.setData(Data(), forType: .init(PasteType.remote))
        m.patience = 5; pb.clearContents(); pb.writeObjects([silent])
        for _ in 0..<4 { m.poll() }
        XCTAssertTrue(m.isLastWriteOurs); XCTAssertEqual(store.items.count, 1)

        // A photo comes as JPEG alone.
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        pb.clearContents(); pb.setData(try XCTUnwrap(rep.representation(using: .jpeg, properties: [:])), forType: .init("public.jpeg")); m.poll()
        XCTAssertEqual(store.items.first?.kind, .image); XCTAssertNotNil(store.payload(for: store.items[0].id)?.first(PasteType.png))

        // Or as a file in a temporary folder, stored on its side. The picture is kept, upright, and never the path.
        let wide = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent("enma-\(UUID()).jpeg")
        defer { try? FileManager.default.removeItem(at: photo) }
        let out = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(out, try XCTUnwrap(wide.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(out))
        for phone in [true, false] {
            let i = NSPasteboardItem()
            i.setString(photo.absoluteString, forType: .fileURL); i.setString(photo.path, forType: .string)
            if phone { i.setData(Data(), forType: .init(PasteType.remote)) }
            pb.clearContents(); pb.writeObjects([i]); m.poll()
            let got = try XCTUnwrap(store.items.first), kept = try XCTUnwrap(store.payload(for: got.id))
            XCTAssertEqual(got.kind, phone ? .image : .file)
            if phone { XCTAssertEqual(got.title, "Image 8 × 16"); XCTAssertNil(kept.string); XCTAssertNil(kept.first(PasteType.fileURL)) }
        }
    }

    /// macOS keeps the folder with a phone's photo closed, so only the original paste can deliver it.
    func testPhotoThatOnlyThePhoneCanGive() throws {
        let (prefs, store, _) = try parts(), pb = NSPasteboard(name: .init("enma-loan-\(UUID())"))
        defer { pb.releaseGlobally() }
        let m = ClipboardMonitor(store: store, prefs: prefs, pasteboard: pb), paster = Paster(store: store, monitor: m, prefs: prefs)
        let folder = dir.appendingPathComponent("shared-pasteboard/items/1"), photo = folder.appendingPathComponent("a.jpeg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: photo); try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: photo.path)
        let i = NSPasteboardItem(); i.setString(photo.absoluteString, forType: .fileURL); i.setData(Data(), forType: .init(PasteType.remote))
        m.patience = 5; pb.clearContents(); pb.writeObjects([i]); m.poll()
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.kind, .file); XCTAssertEqual(paster.loan([item]), .here); XCTAssertEqual(paster.note(for: [item]), "as the phone sent it")
        pb.clearContents(); pb.setString("something newer", forType: .string)
        XCTAssertEqual(paster.loan([item]), .gone)
        m.poll(); XCTAssertEqual(paster.loan([item]), .gone); XCTAssertEqual(paster.loan([store.items[0]]), .none)
    }

    func testFilesAsFileOrPath() async throws {
        let (prefs, store, paster) = try parts(), paths = ["/tmp/My Plan.tar.gz", "/tmp/docs/Makefile"]
        let items = paths.map { ClipItem(kind: .file, title: $0, text: $0, filePaths: [$0]) }
        for (i, p) in zip(items, paths) { store.add(i, payload: ClipReader.files([p])) }
        let b = ActionBuilder(store: store, snippets: SnippetStore(file: SnippetFile(directory: dir, vault: Vault(key: .init(size: .bits256)))), paster: paster, prefs: prefs)
        func rows(_ i: [ClipItem]) async -> [String: String] {
            var out: [String: String] = [:]
            for r in b.details(i) { switch await r.run() { case .text(let s): out[r.title] = s; case .payload(let p): out[r.title] = "file:\(p.items.count)"; default: break } }
            return out
        }
        paster.testDestination = .other
        XCTAssertFalse(prefs.filesAsPath)
        XCTAssertEqual(paster.parts(items, fitted: true, hidingKeys: true), [ClipReader.files(paths)])
        let note = ClipItem(kind: .text, title: "hi", text: "hi")
        store.add(note, payload: ClipReader.text("hi"))
        XCTAssertEqual(paster.parts([note] + items, fitted: false, hidingKeys: true), [ClipReader.text("hi"), ClipReader.files(paths)])
        let one = await rows([items[0]])
        XCTAssertNil(one["File"]); XCTAssertEqual(one["Path"], paths[0]); XCTAssertEqual(one["Name"], "My Plan.tar.gz")
        XCTAssertEqual(one["Name without extension"], "My Plan.tar"); XCTAssertEqual(one["Extension"], "gz")
        XCTAssertEqual(one["Folder"], "tmp"); XCTAssertEqual(one["Folder path"], "/tmp")
        let bare = await rows([items[1]]); XCTAssertNil(bare["Extension"])

        prefs.filesAsPath = true
        XCTAssertEqual(paster.parts(items, fitted: true, hidingKeys: true), [ClipReader.text(paths.joined(separator: "\n"))])
        XCTAssertEqual(b.details([items[0]]).first?.title, "File")
        let two = await rows(items); XCTAssertEqual(two["Files"], "file:2"); XCTAssertEqual(two["Path"], paths.joined(separator: "\n"))
    }

    func testUsageOnlyAfterAYes() async throws {
        let name = "enma-usage-\(UUID())", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var bodies: [[String: Any]] = [], works = false
        func make(_ key: String? = "phc_test") -> Usage {
            Usage(key: key, defaults: d) { r in bodies.append(try! JSONSerialization.jsonObject(with: r.httpBody!) as! [String: Any]); return works }
        }
        let day1 = Date(timeIntervalSince1970: 1_766_900_000), day2 = day1.addingTimeInterval(86_400)
        // No key, not answered yet, or turned off: nothing is counted or sent.
        let none = make(nil); none.count(.paste, now: day1); await none.sendIfDue(now: day2)
        let u = make(); XCTAssertFalse(u.isOn); XCTAssertTrue(u.needsAnswer); XCTAssertFalse(none.needsAnswer); u.count(.paste, now: day1); await u.sendIfDue(now: day2)
        u.answer(false); u.count(.paste, now: day1); await u.sendIfDue(now: day2)
        XCTAssertTrue(bodies.isEmpty); XCTAssertNil(d.object(forKey: "usage-counts")); XCTAssertNil(d.object(forKey: "usage-id"))

        u.answer(true); u.count(.paste, now: day1); u.count(.paste, now: day1); u.count(.tools, now: day1)
        await u.sendIfDue(now: day1); XCTAssertTrue(bodies.isEmpty)
        // No network: kept, and sent with the next try.
        await u.sendIfDue(now: day2); works = true
        await u.sendIfDue(now: day2); await u.sendIfDue(now: day2)
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(Set(bodies[1].keys), ["api_key", "event", "distinct_id", "timestamp", "properties"])
        let p = bodies[1]["properties"] as! [String: Any]
        XCTAssertEqual(Set(p.keys), ["product", "version", "macos", "$process_person_profile", "$geoip_disable", "used_paste", "used_tools"])
        XCTAssertEqual(p["used_paste"] as? Int, 2)
        XCTAssertTrue(make().isOn); XCTAssertFalse(make().needsAnswer)

        // The same number within a month, a new one in the next, and only rounded counts.
        for _ in 0..<47 { u.count(.paste, now: day2) }
        await u.sendIfDue(now: day2.addingTimeInterval(86_400))
        u.count(.paste, now: day1.addingTimeInterval(86_400 * 10)); await u.sendIfDue(now: day1.addingTimeInterval(86_400 * 11))
        let ids = bodies.map { $0["distinct_id"] as! String }
        XCTAssertEqual(ids.count, 4); XCTAssertEqual(ids[1], ids[2]); XCTAssertNotEqual(ids[2], ids[3])
        XCTAssertEqual((bodies[2]["properties"] as! [String: Any])["used_paste"] as? Int, 20)
        XCTAssertNil(d.object(forKey: "usage-counts").flatMap { ($0 as! [String: Int]).isEmpty ? nil : $0 })
        XCTAssertEqual([0, 1, 4, 5, 9, 10, 47, 50, 199, 999].map(Usage.rounded), [0, 1, 2, 5, 5, 10, 20, 50, 100, 500])
        u.answer(false); XCTAssertNil(d.object(forKey: "usage-id"))
    }

    func testMentions() async throws {
        let (prefs, store, paster) = try parts(), f = dir.appendingPathComponent("my file.txt")
        try Data("inside".utf8).write(to: f)
        let item = ClipItem(kind: .file, title: "my file.txt", text: f.path, filePaths: [f.path]), b = ActionBuilder(store: store, snippets: SnippetStore(file: SnippetFile(directory: dir, vault: Vault(key: .init(size: .bits256)))), paster: paster, prefs: prefs)
        let rows = b.promptRow([item, ClipItem(kind: .text, title: "x", text: "fix this")])
        XCTAssertEqual(rows.map(\.title), ["Prompt with @mentions", "Prompt with contents"])
        func said(_ r: RingAction) async -> String { if case .parts(let p) = await r.run() { p[0].string ?? "" } else { "" } }
        let short = await said(rows[0]), long = await said(rows[1])
        XCTAssertTrue(short.contains("@\"\(f.path)\"")); XCTAssertTrue(short.contains("fix this")); XCTAssertFalse(short.contains("inside"))
        XCTAssertTrue(long.contains("inside"))
        XCTAssertEqual(PasteFit.mentions(["/a/b", "/a c"]), "@/a/b @\"/a c\" ")
    }

    func testTools() async throws {
        let m = ExampleModel(["Ann Lee", "Bo Chan", "Cher"])
        m.write(0, "Lee, Ann")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(m.results, ["Lee, Ann", "Chan, Bo", "Cher"]); XCTAssertEqual(m.missed, [2])
        XCTAssertEqual(ExampleModel.lines(["a\n\nb\r\nc\n"]), ["a", "b", "c"])
        let secret = ClipItem(kind: .text, title: "x", text: "a\nb", sensitive: true), one = ClipItem(kind: .text, title: "x", text: "a"), pic = ClipItem(kind: .image, title: "x")
        XCTAssertNotNil(ToolPanels.refusal(.pipe, [secret], \.text)); XCTAssertNil(ToolPanels.refusal(.pipe, [pic], \.text)); XCTAssertNotNil(ToolPanels.refusal(.pipe, [pic, one], \.text)); XCTAssertNotNil(ToolPanels.refusal(.example, [pic, one], \.text)); XCTAssertNil(ToolPanels.refusal(.pipe, [one], \.text))
        XCTAssertNotNil(ToolPanels.refusal(.example, [one], \.text)); XCTAssertNil(ToolPanels.refusal(.example, [one, one], \.text))
        let (prefs, _, _) = try parts(), p = PipeModel(input: "b\na", folder: nil)
        p.command = "sort"; XCTAssertFalse(p.isReady)
        p.run(); while p.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(p.output, "a\nb"); XCTAssertTrue(p.isReady)
        p.command = "sort -r"; XCTAssertFalse(p.isReady, "an old result must not be pasted for a new command")
        p.save(prefs); p.save(prefs)
        XCTAssertEqual(Preferences(url: prefs.url).pipes, ["sort -r"])
        // The first choice is ready at once. Writing something else means return runs what was written.
        let q = PipeModel(input: "b\na", folder: nil, saved: ["cat"])
        XCTAssertEqual(q.choices.first?.command, "cat"); XCTAssertEqual(q.index, 0)
        q.command = "so"; XCTAssertNil(q.index)
        XCTAssertTrue(q.move(1)); XCTAssertEqual(q.index, 0); XCTAssertEqual(q.choices[0].command, "sort -u")
        q.enter(); while q.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(q.output, "a\nb"); XCTAssertTrue(q.isReady)
    }

    func testScratchpadEditor() throws {
        let (prefs, _, paster) = try parts()
        let pad = Scratchpad(prefs: prefs, paster: paster, folder: dir)
        _ = pad.demo("")
        let v = try XCTUnwrap(pad.editor)
        for s in ["- [ ] milk"] { v.insertText(s, replacementRange: v.selectedRange()) }
        v.insertNewline(nil); v.insertText("eggs", replacementRange: v.selectedRange())
        XCTAssertEqual(v.string, "- [ ] milk\n- [ ] eggs"); XCTAssertEqual(pad.text, v.string)
        v.insertNewline(nil); v.insertNewline(nil)
        v.insertText("3 × 4 =", replacementRange: v.selectedRange())
        XCTAssertEqual(pad.answer, "12")
        v.insertTab(nil)
        XCTAssertEqual(v.string, "- [ ] milk\n- [ ] eggs\n3 × 4 = 12"); XCTAssertNil(pad.answer)
        pad.archive()
        XCTAssertEqual(pad.text, "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Scratchpad Archive").path).count, 1)
    }

    func testScratchpadVim() throws {
        let (prefs, _, paster) = try parts()
        let pad = Scratchpad(prefs: prefs, paster: paster, folder: dir)
        _ = pad.demo("one two\nthree 😀 four")
        let v = try XCTUnwrap(pad.editor)
        XCTAssertNil(pad.vim)
        prefs.scratchpadVim = true
        XCTAssertEqual(pad.vim?.mode, .normal)
        func type(_ s: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
            for c in s { v.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: code)!) }
        }
        func esc() { type("\u{1B}", code: 53) }
        type("ggdw"); XCTAssertEqual(v.string, "two\nthree 😀 four"); XCTAssertEqual(pad.text, v.string)
        type("jwx"); XCTAssertEqual(v.string, "two\nthree  four")
        type("u"); XCTAssertEqual(v.string, "two\nthree 😀 four")
        // Writing is the page's own, and one "u" takes all of it back.
        type("ggA"); XCTAssertEqual(pad.vim?.mode, .insert); XCTAssertEqual(v.selectedRange().location, 3)
        v.insertText("!", replacementRange: v.selectedRange()); v.insertText("?", replacementRange: v.selectedRange()); esc()
        XCTAssertEqual(v.string, "two!?\nthree 😀 four"); XCTAssertEqual(pad.vim?.mode, .normal)
        type("j."); XCTAssertEqual(v.string, "two!?\nthree 😀 four!?")
        type("uu"); XCTAssertEqual(v.string, "two\nthree 😀 four")
        type("r", .control); XCTAssertEqual(v.string, "two!?\nthree 😀 four")
        // A selection made with the mouse can be used by a command.
        v.setSelectedRange(NSRange(location: 0, length: 3)); XCTAssertEqual(pad.vim?.mode, .visual)
        type("d"); XCTAssertEqual(v.string, "!?\nthree 😀 four")
        type("Vj"); XCTAssertEqual(v.selectedRange(), NSRange(location: 0, length: 16)); XCTAssertEqual(pad.vim?.mode, .visualLine)
        esc(); type("2d"); XCTAssertEqual(pad.vim?.keys, "2d"); esc(); XCTAssertEqual(pad.vim?.keys, "")
        type(":w"); type("\r", code: 36)
        XCTAssertEqual(try String(contentsOf: pad.url, encoding: .utf8), v.string)
        prefs.scratchpadVim = false
        XCTAssertNil(pad.vim); XCTAssertTrue(v.allowsUndo)
        XCTAssertNil(PadTextView.change(from: "a", to: "a"))
        let e = try XCTUnwrap(PadTextView.change(from: "a😀b", to: "a😁b")); XCTAssertEqual(e.0, NSRange(location: 1, length: 2)); XCTAssertEqual(e.1, "😁")
    }

    func testBlockedClipboard() throws {
        let (prefs, store, _) = try parts(), pb = NSPasteboard(name: .init("enma-blocked-\(UUID())"))
        defer { pb.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, prefs: prefs, pasteboard: pb)
        var access = ClipboardAccess.denied
        monitor.checkAccess = { access }; monitor.patience = 5
        pb.clearContents(); pb.setString("kept for later", forType: .string)
        monitor.poll(); XCTAssertTrue(store.items.isEmpty)
        // The copy made while it was blocked is saved as soon as it is allowed.
        access = .fine
        monitor.poll(); XCTAssertEqual(store.items.map(\.title), ["kept for later"])
    }

    func testDragOut() throws {
        let (_, store, _) = try parts()
        let png = Data([1, 2, 3])
        let item = ClipItem(kind: .image, title: "Image"); store.add(item, payload: ClipPayload(items: [[PasteType.png: png]]))
        let u = try XCTUnwrap(DragOut.files(of: item, store).first)
        XCTAssertEqual(u.pathExtension, "png"); XCTAssertEqual(try Data(contentsOf: u), png)
        XCTAssertEqual(DragOut.files(of: ClipItem(kind: .file, title: "a", filePaths: ["/tmp/a", "/tmp/b"]), store).map(\.path), ["/tmp/a", "/tmp/b"])
        XCTAssertEqual(DragOut.files(of: ClipItem(kind: .text, title: "a", text: "a"), store), [])
        try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
    }

    func testConfig() throws {
        let url = dir.appendingPathComponent("config")
        try "theme = light\nbackground-blur = macos-glass-clear\nscratchpad-key = ctrl+n\nbackground-opacity = 0.4\n".write(to: url, atomically: true, encoding: .utf8)
        let p = Preferences(url: url)
        XCTAssertEqual(p.problems, []); XCTAssertEqual(p.look.palettes.isDark, false); XCTAssertEqual(p.look.blur, .clear); XCTAssertEqual(p.scratchpadKey, "ctrl+n")
        p.look.blur = .none
        let fresh = Preferences(url: dir.appendingPathComponent("new-config")).look
        XCTAssertEqual(fresh, Look()); XCTAssertEqual(fresh.theme, "12-bit Rainbow"); XCTAssertEqual(fresh.palettes.isDark, true); XCTAssertEqual(fresh.opening, .peek)
        // Settings that are not the user's own must not lead to the user's own page.
        XCTAssertEqual(p.scratchpadFile, "")
        XCTAssertTrue(Themes.all().contains { $0.name == Themes.standard.name && Themes.scheme($0.url) != nil })
        for q in [Palette.dark, .light, Palette(Themes.standard)] { for a in Look.accents { XCTAssertGreaterThanOrEqual(Scheme.contrast(q.accent(a.dark, a.light), q.ground), 4.45, a.name) } }
        XCTAssertNotNil(Look.color("magenta"))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("background-blur = none"))
        try "theme = No Such Theme\nscratchpad-key = n\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(Preferences(url: url).problems.count, 2)
        try XCTSkipUnless(Themes.hasGhostty)
        let d = try XCTUnwrap(Themes.palettes("dracula"))
        XCTAssertEqual(d.isDark, true); XCTAssertEqual(d.dark.ground, 0x282A36)
        XCTAssertNil(Themes.palettes("dark:Dracula,light:Nope"))
        XCTAssertNil(Themes.palettes("../../etc/passwd"))
        // Every theme that can be picked must give readable text.
        var count = 0
        for e in Themes.all() {
            guard let s = Themes.scheme(e.url) else { continue }
            let q = Palette(s); count += 1
            for c in [q.text, q.soft, q.dim, q.blue, q.green, q.red, q.orange, q.cyan, q.magenta] where Scheme.contrast(c, q.ground) < 4.45 { XCTFail("\(e.name) has unreadable text"); break }
        }
        print("themes checked:", count)
    }

    func testOpenKey() throws {
        defer { KeyCombo.open = KeyCombo("option+v")! }
        let url = dir.appendingPathComponent("config")
        func read(_ s: String) throws -> Preferences { try s.write(to: url, atomically: true, encoding: .utf8); return Preferences(url: url) }
        XCTAssertEqual(try read("open-key = cmd+v\n").problems, []); XCTAssertEqual(KeyCombo.open.label, "⌘V"); XCTAssertTrue(KeyCombo.open.isPaste)
        XCTAssertTrue(KeyCombo.open.matches(9, .maskCommand)); XCTAssertFalse(KeyCombo.open.matches(9, [.maskCommand, .maskShift])); XCTAssertFalse(KeyCombo.open.matches(9, .maskAlternate))
        // X is a key of the list, and one key cannot do two things.
        XCTAssertEqual(try read("open-key = option+x\n").problems.count, 1); XCTAssertEqual(KeyCombo.open.label, "⌥V")
        XCTAssertEqual(try read("open-key = control+b\nscratchpad-key = ctrl+b\n").problems.count, 1)
        let p = try read("")
        p.openKey = "control+v"; XCTAssertEqual(KeyCombo.open.label, "⌃V"); XCTAssertEqual(Preferences(url: url).openKey, "control+v")
    }

    func testPasswordIsSeenOnlyOnRequest() async throws {
        let (prefs, store, paster) = try parts()
        var i = ClipItem(kind: .text, title: "SGVsbG8gd29ybGQh", text: "SGVsbG8gd29ybGQh", sensitive: true); i.password = true
        store.add(i, payload: ClipReader.text(i.text))
        let rows = ActionBuilder(store: store, snippets: SnippetStore(file: SnippetFile(directory: dir, vault: Vault(key: .init(size: .bits256)))), paster: paster, prefs: prefs).details([store.items[0]])
        XCTAssertEqual(rows.prefix(2).map(\.title), ["Paste it", "See it"])
        XCTAssertFalse(rows.contains { ($0.title + $0.preview).contains("SGVs") || $0.preview.contains("Hello") })
        let real = Owner.ask; defer { Owner.ask = real }
        var asked = 0
        for refused in [Owner.Answer.no, .unavailable] {
            Owner.ask = { _ in asked += 1; return refused }
            guard case .message(let m) = await rows[1].run() else { return XCTFail() }
            XCTAssertFalse(m.contains(i.text))
        }
        Owner.ask = { _ in asked += 1; return .yes }
        guard case .reveal(let s) = await rows[1].run() else { return XCTFail() }
        XCTAssertEqual(s, i.text); XCTAssertEqual(asked, 3)
        prefs.askToSee = false; Owner.ask = { _ in XCTFail(); return .no }
        guard case .reveal = await rows[1].run() else { return XCTFail() }
        // A password of digits must not turn up as a number to add.
        let builder = ActionBuilder(store: store, snippets: SnippetStore(file: SnippetFile(directory: dir, vault: Vault(key: .init(size: .bits256)))), paster: paster, prefs: prefs)
        func hidden(_ s: String, _ password: Bool?) -> ClipItem {
            var c = ClipItem(kind: .text, title: s, text: s, sensitive: true); c.password = password
            store.add(c, payload: ClipReader.text(s)); return store.items[0]
        }
        let pin = hidden("482913", true), code = hidden("771204", nil), plain = ClipItem(kind: .text, title: "5", text: "5")
        store.add(plain, payload: ClipReader.text("5"))
        for set in [[pin], [code], [pin, plain]] {
            for r in builder.details(set) + builder.tools(set) { XCTAssertFalse(["482913", "771204", "482918"].contains { (r.title + r.preview).replacingOccurrences(of: ",", with: "").contains($0) }, r.title) }
        }
    }

    func testPiecesForR() throws {
        let (prefs, store, paster) = try parts()
        let b = ActionBuilder(store: store, snippets: SnippetStore(file: SnippetFile(directory: dir, vault: Vault(key: .init(size: .bits256)))), paster: paster, prefs: prefs)
        func item(_ s: String, sensitive: Bool = false) -> ClipItem {
            store.add(ClipItem(kind: Classifier.kind(of: s), title: s, text: s, sensitive: sensitive), payload: ClipReader.text(s)); return store.items[0]
        }
        let list = item((1...9).map { "- `name\($0)`" }.joined(separator: "\n")), plain = item("one\ntwo")
        XCTAssertEqual(b.pieces([list])?.map(\.value), (1...9).map { "name\($0)" })
        XCTAssertTrue(b.tools([list]).contains { $0.title == "Paste part by part" })
        XCTAssertEqual(b.pieces([plain])?.map(\.value), ["one", "two"])
        XCTAssertTrue(b.tools([plain]).contains { $0.title == "Paste line by line" })
        let names = ["pandeyrajesh", "rajesh.pandey.in", "rajeshpandey.me", "therajeshpandey", "iamrajeshpandey", "itsrajeshpandey", "thisisrajeshpandey", "realrajeshpandey", "mrrajeshpandey"]
        let real = names.map { "- `\($0)`" }.joined(separator: "\n")
        XCTAssertFalse(Classifier.looksSensitive(real))
        XCTAssertEqual(b.pieces([item(real)])?.map(\.value), names)
        XCTAssertNil(b.pieces([list, plain])); XCTAssertNil(b.pieces([item("one line")])); XCTAssertNil(b.pieces([item("a\nb", sensitive: true)]))
    }

    func testPrompts() throws {
        let url = dir.appendingPathComponent("config")
        var p = Preferences(url: url); XCTAssertEqual(p.prompts, SavedPrompt.starters); XCTAssertEqual(p.problems, [])
        p.prompts = [SavedPrompt(name: "To: Sam", instruction: "Be\nkind: always", direct: true), SavedPrompt(name: "half", instruction: "")]
        p = Preferences(url: url); XCTAssertEqual(p.prompts, [SavedPrompt(name: "To  Sam", instruction: "Be kind: always", direct: true)])
        p.prompts = []
        p = Preferences(url: url); XCTAssertEqual(p.prompts, []); XCTAssertEqual(p.problems, [])
        try "prompt = no colon\nvim-keys = true\n".write(to: url, atomically: true, encoding: .utf8)
        p = Preferences(url: url); XCTAssertEqual(p.problems.count, 1); XCTAssertTrue(p.vimKeys); XCTAssertTrue(p.shiftGoesBack)
    }

    /// Slow, and its words vary, so it runs only when asked for with ENMA_AI=1.
    func testStarterPrompts() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ENMA_AI"] != nil && Assistant.unavailable == nil)
        let note = "Hey so the login token expires after 15 minutes and the refresh call was failing because of a CORS change we shipped Tuesday. I have a fix but it needs review from platform. If we merge by 4pm it goes out today, otherwise Monday."
        for p in SavedPrompt.starters {
            var out = ""
            try await Assistant.run(.init(title: p.name, symbol: "", instruction: p.instruction + " Return only the result."), on: .text(p.name.hasPrefix("Median") ? "1240.50\n310.5\n89\n42.75\n18.25\n960" : note)) { out = $0 }
            print("##", p.name, "\n" + out)
            if p.name.hasPrefix("Median") { XCTAssertTrue(out.contains("199.75") && out.contains("443.5")) }
        }
    }

    /// Real key events, given straight to the handler. Nothing is posted to the system.
    func testMarkDelay() async throws {
        let url = dir.appendingPathComponent("config")
        func read(_ s: String) throws -> Preferences { try s.write(to: url, atomically: true, encoding: .utf8); return Preferences(url: url) }
        XCTAssertEqual(try read("").markDelay, 180)
        XCTAssertEqual(try read("mark-delay = 50\n").problems.count, 1)
        let p = try read("mark-delay = 0\n"); XCTAssertEqual(p.problems, []); XCTAssertEqual(p.markDelay, 0)
        p.markDelay = 600; XCTAssertEqual(Preferences(url: url).markDelay, 600)

        let tap = HotkeyTap(); var held = 0, marked = 0
        tap.isOpen = { true }; tap.hold = { _ in held += 1; return false }; tap.mark = { marked += 1 }
        func press(_ code: CGKeyCode, down: Bool = true) {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            e.flags = .maskAlternate
            _ = tap.handle(down ? .keyDown : .keyUp, e)
        }
        func hold(_ seconds: Double) async throws { press(9); try await Task.sleep(for: .seconds(seconds)); press(9, down: false) }
        try await hold(0.4); XCTAssertEqual(held, 1)
        tap.markDelay = 1; try await hold(0.4); XCTAssertEqual(held, 1, "let go before the delay")
        try await hold(1.3); XCTAssertEqual(held, 2)
        press(46); XCTAssertEqual(marked, 1)
        tap.markDelay = 0; try await hold(0.5); press(46); XCTAssertEqual(held, 2); XCTAssertEqual(marked, 1)

        defer { KeyList.marking = true }
        let all = KeyList.all.count
        KeyList.marking = false; XCTAssertEqual(KeyList.all.count, all - 2)
    }

    func testClearKey() {
        defer { KeyCombo.open = KeyCombo("option+v")! }
        let tap = HotkeyTap(); var open = true, searching = false, cleared = 0, sent: [RingMachine.Input] = []
        tap.isOpen = { open }; tap.isSearching = { searching }; tap.clear = { cleared += 1 }
        tap.send = { sent.append($0); if $0 == .cancel { open = false } }
        func press(_ flags: CGEventFlags, again: Bool = false) -> Bool {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true)!
            e.flags = flags; e.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
            return tap.handle(.keyDown, e)
        }
        XCTAssertFalse(press(.maskAlternate)); XCTAssertEqual(sent, [.delete]); XCTAssertEqual(cleared, 0)
        XCTAssertFalse(press([.maskAlternate, .maskCommand])); XCTAssertEqual(sent, [.delete, .cancel]); XCTAssertEqual(cleared, 1)
        XCTAssertFalse(press([.maskAlternate, .maskCommand], again: true), "still down, so not for the app behind"); XCTAssertEqual(cleared, 1)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: false)!; XCTAssertFalse(tap.handle(.keyUp, up))
        XCTAssertTrue(press(.maskCommand), "with the list closed the key belongs to the app"); XCTAssertEqual(cleared, 1)
        open = true; searching = true; _ = press([.maskAlternate, .maskCommand]); XCTAssertEqual(cleared, 1)
        // With ⌘ held to keep the list open, ⌘⌫ is still the ordinary delete.
        KeyCombo.open = KeyCombo("command+v")!; searching = false; open = true; sent = []
        XCTAssertFalse(press(.maskCommand)); XCTAssertEqual(sent, [.delete]); XCTAssertEqual(cleared, 1)
        XCTAssertFalse(press([.maskCommand, .maskAlternate])); XCTAssertEqual(cleared, 2)
    }

    /// Everything macOS does for the keys is replaced, so nothing is registered, listened to or posted.
    func testListensOnlyWhileNeeded() async throws {
        defer { KeyCombo.open = KeyCombo("option+v")! }
        KeyCombo.open = KeyCombo("option+v")!
        let tap = HotkeyTap(), alt = CGEventFlags.maskAlternate, v = HotKey(9, .maskAlternate)
        var listening = false, starts = 0, allowed = true, taken = false, keys: [HotKey] = [], flags = alt, down = true, secure = false
        var machine = RingMachine(), queueing = false, pasted: [Int] = [], held = 0, pads = 0, lost = 0
        tap.listen = { guard allowed else { return nil }; XCTAssertFalse(listening); listening = true; starts += 1; return { listening = false } }
        tap.register = { guard !taken else { return nil }; XCTAssertEqual(keys, []); keys = $0; return { keys = [] } }
        tap.flagsNow = { flags }; tap.isDown = { _ in down }; tap.isSecure = { secure }
        tap.isOpen = { machine.isOpen }; tap.isQueueActive = { queueing }
        tap.send = { if case .paste(let i) = machine.handle($0, count: 3) { pasted.append(i) } }
        tap.hold = { _ in held += 1; return false }; tap.togglePad = { pads += 1 }; tap.lost = { lost += 1 }
        func idle() async throws -> Bool { try await Task.sleep(for: .milliseconds(30)); return !listening }
        @discardableResult func key(_ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags = .maskAlternate, again: Bool = false) -> Bool {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown)!
            e.flags = flags; e.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
            return tap.handle(type, e)
        }
        func press(_ k: HotKey, ago: Double = 0) { tap.pressed(k, at: ProcessInfo.processInfo.systemUptime - ago) }

        // No permission, so nothing is watched either.
        tap.padKey = KeyCombo("control+option+n"); allowed = false
        XCTAssertFalse(tap.start()); XCTAssertFalse(tap.isRunning); tap.keysChanged(); XCTAssertEqual(keys, [])
        allowed = true; XCTAssertTrue(tap.start()); XCTAssertTrue(tap.isRunning)
        let pad = HotKey(45, [.maskControl, .maskAlternate])
        XCTAssertEqual(keys, [v, HotKey(9, [.maskAlternate, .maskShift]), pad])
        for k in keys { XCTAssertEqual(HotKey(id: k.id), k) }
        var quiet = try await idle(); XCTAssertTrue(quiet, "nothing to listen for")

        // The ordinary way: open, move, let go. The listener hears the rest and the open list is not opened again.
        press(v); XCTAssertTrue(machine.isOpen); XCTAssertTrue(listening); XCTAssertEqual(machine.index, 0)
        press(v); XCTAssertEqual(machine.index, 0, "the listener has this press already")
        XCTAssertFalse(key(.keyDown, 9, again: true)); XCTAssertTrue(key(.keyUp, 9), "macOS has to see the key come up, or it ignores the next press")
        XCTAssertFalse(key(.keyDown, 9)); XCTAssertFalse(key(.keyUp, 9)); XCTAssertEqual(machine.index, 1)
        quiet = try await idle(); XCTAssertFalse(quiet, "the list is open")
        key(.flagsChanged, 58, []); XCTAssertEqual(pasted, [1])
        quiet = try await idle(); XCTAssertTrue(quiet)

        // Return closes the list and must not go on in the app behind it.
        press(v); key(.keyUp, 9); XCTAssertFalse(key(.keyDown, 36)); XCTAssertEqual(pasted, [1, 0])
        quiet = try await idle(); XCTAssertFalse(quiet, "return is still down")
        XCTAssertFalse(key(.keyDown, 36, again: true)); XCTAssertFalse(key(.keyUp, 36))
        quiet = try await idle(); XCTAssertTrue(quiet)

        // Both let go before the listener was there. Pastes once and marks nothing.
        flags = []; down = false; pasted = []; press(v)
        XCTAssertEqual(pasted, [0]); XCTAssertFalse(machine.isOpen)
        press(v, ago: 0.05); XCTAssertEqual(pasted, [0], "waited behind the first")
        quiet = try await idle(); XCTAssertTrue(quiet)
        press(v, ago: 3); XCTAssertEqual(pasted, [0], "too late to paste")
        // Only V was let go, so the list stays open and holding does not start.
        flags = alt; press(v); try await Task.sleep(for: .seconds(0.45)); XCTAssertEqual(held, 0); XCTAssertTrue(machine.isOpen)
        press(v, ago: 0.6); XCTAssertEqual(machine.index, 1, "a second press the listener came too late for still counts")
        key(.flagsChanged, 58, []); XCTAssertEqual(pasted, [0, 1]); quiet = try await idle(); XCTAssertTrue(quiet)
        // V is still down.
        down = true; press(v); try await Task.sleep(for: .seconds(0.45)); XCTAssertEqual(held, 1); key(.keyUp, 9); key(.flagsChanged, 58, [])

        quiet = try await idle(); XCTAssertTrue(quiet)
        var passed: [HotKey] = []; tap.pass = { XCTAssertEqual(keys, [], "or it would come straight back"); passed.append($0) }
        secure = true; press(v); XCTAssertFalse(machine.isOpen); XCTAssertFalse(listening); XCTAssertEqual(passed, [v]); secure = false
        try await Task.sleep(for: .seconds(0.3)); XCTAssertEqual(keys.count, 3); quiet = try await idle(); XCTAssertTrue(quiet)
        press(pad); XCTAssertEqual(pads, 1); XCTAssertTrue(listening); XCTAssertTrue(key(.keyUp, 45, pad.flags))
        quiet = try await idle(); XCTAssertTrue(quiet)

        // The queue, and the scratchpad key while it runs.
        queueing = true; tap.settle(); quiet = try await idle(); XCTAssertFalse(quiet)
        XCTAssertFalse(key(.keyDown, 45, pad.flags)); press(pad); XCTAssertEqual(pads, 2); key(.keyUp, 45, pad.flags)
        queueing = false; tap.settle(); quiet = try await idle(); XCTAssertTrue(quiet)

        // Other keys in Preferences. ⌘V has to be listened for, or no app would get it.
        tap.padKey = nil; KeyCombo.open = KeyCombo("control+v")!; tap.keysChanged(); XCTAssertEqual(keys, [HotKey(9, .maskControl)])
        KeyCombo.open = KeyCombo("command+v")!; tap.keysChanged(); XCTAssertEqual(keys, [])
        quiet = try await idle(); XCTAssertFalse(quiet)
        KeyCombo.open = KeyCombo("option+b")!; tap.keysChanged(); XCTAssertEqual(keys.map(\.code), [11, 11])
        quiet = try await idle(); XCTAssertTrue(quiet)
        taken = true; KeyCombo.open = KeyCombo("option+v")!; tap.keysChanged(); quiet = try await idle(); XCTAssertFalse(quiet, "another app has the key")
        taken = false; tap.keysChanged(); XCTAssertEqual(keys.count, 2); quiet = try await idle(); XCTAssertTrue(quiet)

        // The key-up never comes.
        press(v); key(.flagsChanged, 58, []); XCTAssertFalse(machine.isOpen)
        try await Task.sleep(for: .seconds(5.2)); XCTAssertFalse(listening)

        // The permission was taken away and given back.
        let before = starts; allowed = false; press(v); XCTAssertFalse(machine.isOpen); XCTAssertFalse(tap.isRunning); XCTAssertEqual(lost, 1); XCTAssertEqual(keys, [])
        allowed = true; XCTAssertTrue(tap.start()); XCTAssertEqual(keys.count, 2); XCTAssertEqual(starts, before + 1)
    }

    func testNavigationKeys() {
        let tap = HotkeyTap(); var sent: [RingMachine.Input] = [], pane = RingMachine.Pane.list
        tap.isOpen = { true }; tap.pane = { pane }; tap.send = { sent.append($0) }
        func press(_ code: CGKeyCode, shift: Bool = false) -> RingMachine.Input? {
            sent = []
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            e.flags = shift ? [.maskAlternate, .maskShift] : .maskAlternate
            XCTAssertFalse(tap.handle(.keyDown, e)); return sent.first
        }
        let hjkl: [CGKeyCode] = [4, 38, 40, 37]
        XCTAssertEqual(hjkl.map { press($0) }, [nil, nil, nil, nil], "kept free")
        XCTAssertEqual(press(125), .next); XCTAssertEqual(press(126), .previous)
        XCTAssertEqual(press(9), .trigger(reverse: false)); XCTAssertEqual(press(9, shift: true), .trigger(reverse: true))
        for (code, input, p) in [(CGKeyCode(7), RingMachine.Input.tools, RingMachine.Pane.tools), (2, .details, .details), (1, .snippets, .snippets), (0, .ai, .ai)] {
            pane = .list; XCTAssertEqual(press(code, shift: true), input, "shift still opens")
            pane = p; XCTAssertEqual(press(code), input); XCTAssertEqual(press(code, shift: true), .previous)
        }
        tap.vimKeys = true; tap.shiftGoesBack = false
        XCTAssertEqual(hjkl.map { press($0) }, [.previous, .next, .previous, .next])
        XCTAssertEqual(press(0, shift: true), .ai); XCTAssertEqual(press(9, shift: true), .trigger(reverse: false)); XCTAssertEqual(press(125), .next)
    }

    func testAgents() {
        XCTAssertEqual(Agent.running("Ss   -zsh\nS+   claude --resume\n"), .claude)
        XCTAssertEqual(Agent.running("S+   node /opt/homebrew/bin/codex\n"), .codex)
        XCTAssertNil(Agent.running("S    claude\nS+   vim claude.md\n"))
        XCTAssertNil(Agent.running("Ss+  -zsh\n"))
    }

    func testNeovim() async throws {
        try XCTSkipUnless(Vim.isInstalled)
        let file = dir.appendingPathComponent("it's a test.ts")
        try "const a = 1\nconst b = 2\nconst c = 3\n".write(to: file, atomically: true, encoding: .utf8)
        var fd: Int32 = 0, name = [CChar](repeating: 0, count: 128)
        var slave: Int32 = 0
        XCTAssertEqual(openpty(&fd, &slave, &name, nil, nil), 0)
        let p = Process(), end = FileHandle(fileDescriptor: slave)
        // "script" gives Neovim a terminal of its own.
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        p.arguments = ["-q", "/dev/null", "nvim", "--clean", file.path]
        p.environment = ProcessInfo.processInfo.environment.merging(["TERM": "xterm-256color", "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]) { $1 }
        p.standardInput = end; p.standardOutput = end; p.standardError = end
        let master = FileHandle(fileDescriptor: fd)
        master.readabilityHandler = { _ = $0.availableData }
        try p.run()
        defer { master.readabilityHandler = nil; p.terminate() }
        try await Task.sleep(for: .seconds(2))
        let child = try await XCTUnwrapAsync(await runTool("/usr/bin/pgrep", ["-P", "\(p.processIdentifier)"])).trimmingCharacters(in: .whitespacesAndNewlines)
        let tty = try await XCTUnwrapAsync(await runTool("/bin/ps", ["-o", "tty=", "-p", child])).trimmingCharacters(in: .whitespacesAndNewlines)
        let vim = try await XCTUnwrapAsync(await Vim.running(tty))
        let place = try await XCTUnwrapAsync(await vim.place())
        XCTAssertEqual(place.language, "typescript"); XCTAssertEqual(place.line, 1)
        XCTAssertEqual(place.file.map { ($0 as NSString).lastPathComponent }, "it's a test.ts")
        let opened = await vim.open(file.path, line: 3, column: 7)
        XCTAssertTrue(opened)
        let after = await vim.place()
        XCTAssertEqual(after?.line, 3)
    }
    private func XCTUnwrapAsync<T>(_ v: T?) throws -> T { try XCTUnwrap(v) }

    func testTerminalSplash() throws {
        // A saved copy of the site's list, given only when checking by hand.
        guard let sample = ProcessInfo.processInfo.environment["ENMA_SPLASH"].map({ URL(fileURLWithPath: $0) }) else { throw XCTSkip("no sample") }
        XCTAssertGreaterThan(Scheme.terminalSplash(try Data(contentsOf: sample)).count, 200)
    }
}

final class ContactTests: XCTestCase {
    func testLinksCarryOnlyTheVersions() {
        XCTAssertEqual(Contact.mail(to: "me@example.com", about: "Enma 1, macOS 27.2")?.absoluteString,
                       "mailto:me@example.com?subject=Enma%20feedback&body=%0A%0AEnma%201,%20macOS%2027.2")
        XCTAssertEqual(Contact.issue(at: "https://example.com/issues/new", about: "Enma 1")?.absoluteString,
                       "https://example.com/issues/new?body=%0A%0AEnma%201")
    }
    func testMissingAddressesShowNothing() {
        XCTAssertNil(Contact.mail(to: nil, about: "")); XCTAssertNil(Contact.mail(to: "", about: ""))
        XCTAssertNil(Contact.issue(at: nil, about: "")); XCTAssertNil(Contact.web("")); XCTAssertNil(Contact.web("http://example.com"))
    }
}

@MainActor final class UpdaterTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-update-tests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func app(_ name: String, _ version: String) throws -> URL {
        let u = dir.appendingPathComponent("\(name)/Enma.app"), c = u.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        try (["CFBundleShortVersionString": version] as NSDictionary).write(to: c.appendingPathComponent("Info.plist"))
        return u
    }
    private func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
    private func feed(_ v: String) -> Data {
        Data(#"{"tag_name":"v\#(v)","draft":false,"prerelease":false,"assets":[{"name":"Enma.zip","browser_download_url":"https://github.com/RajeshPandey057/enma/releases/download/v\#(v)/Enma.zip"}]}"#.utf8)
    }
    private func updater(_ old: URL, says: String, has: String, trusted: @escaping (URL, URL) -> Bool = { _, _ in true }) throws -> Updater {
        let new = try app("new", has), zip = dir.appendingPathComponent("Enma.zip")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-c", "-k", "--keepParent", new.path, zip.path]
        try p.run(); p.waitUntilExit()
        return Updater(app: old, version: "0.1.0", fetch: { [feed] _ in feed(says) }, download: { _ in zip }, trusted: trusted)
    }

    func testNewVersionReplacesTheOldOne() async throws {
        let old = try app("old", "0.1.0"), u = try updater(old, says: "0.2.0", has: "0.2.0")
        await u.checkIfDue(); XCTAssertEqual(u.state, .ready("0.2.0")); XCTAssertEqual(version(old), "0.1.0", "nothing changes before the install")
        XCTAssertTrue(u.install()); XCTAssertEqual(version(old), "0.2.0"); XCTAssertFalse(u.install())
    }
    func testBadDownloadsAreThrownAway() async throws {
        let old = try app("old", "0.1.0")
        let stranger = try updater(old, says: "0.2.0", has: "0.2.0", trusted: { _, _ in false })
        await stranger.check(); XCTAssertEqual(stranger.state, .failed(Updater.Problem.stranger.rawValue)); XCTAssertFalse(stranger.install())
        let mixed = try updater(old, says: "0.3.0", has: "0.2.0")
        await mixed.check(); XCTAssertEqual(mixed.state, .failed(Updater.Problem.mixedUp.rawValue))
        // Changed on the disk while it waited.
        var fine = true
        let later = try updater(old, says: "0.2.0", has: "0.2.0", trusted: { _, _ in fine })
        await later.check(); fine = false; XCTAssertFalse(later.install())
        XCTAssertEqual(version(old), "0.1.0")
    }
    func testChecksOnceADay() async throws {
        let old = try app("old", "0.1.0"); var asked = 0, works = true
        let u = Updater(app: old, version: "0.1.0", fetch: { [feed] _ in asked += 1; if !works { throw URLError(.timedOut) }; return feed("0.1.0") }, download: { $0 }, trusted: { _, _ in true })
        let t = Date()
        await u.checkIfDue(now: t); await u.checkIfDue(now: t + 80_000); XCTAssertEqual(asked, 1); XCTAssertEqual(u.state, .current)
        works = false; await u.checkIfDue(now: t + 90_000); XCTAssertEqual(u.state, .failed("Could not reach GitHub."))
        await u.checkIfDue(now: t + 91_000); await u.checkIfDue(now: t + 94_000); XCTAssertEqual(asked, 3)
    }
    func testVersionsAndReleases() {
        for (a, b) in [("0.2", "0.1.9"), ("0.10.0", "0.9.0"), ("1.0", "0.9.9")] { XCTAssertTrue(Updater.isNewer(a, than: b)); XCTAssertFalse(Updater.isNewer(b, than: a)) }
        for a in ["0.1", "0.1.0", "", "beta", "0.2-beta"] { XCTAssertFalse(Updater.isNewer(a, than: "0.1.0"), a) }
        XCTAssertEqual(Updater.release(feed("0.2.0"))?.version, "0.2.0")
        XCTAssertNil(Updater.release(Data(String(decoding: feed("0.2.0"), as: UTF8.self).replacingOccurrences(of: "RajeshPandey057/enma/releases", with: "other/enma/releases").utf8)))
        XCTAssertNil(Updater.release(Data(String(decoding: feed("0.2.0"), as: UTF8.self).replacingOccurrences(of: #""draft":false"#, with: #""draft":true"#).utf8)))
    }
    /// With real signatures, from two of Apple's own apps.
    func testOnlyTheSameSignedAppIsTrusted() throws {
        let a = URL(fileURLWithPath: "/System/Applications/Calculator.app"), b = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        XCTAssertTrue(Updater.sameDeveloper(a, a)); XCTAssertFalse(Updater.sameDeveloper(b, a))
        // An exact copy is fine, one with an added file is not. macOS does not let its own apps be copied, so this one is signed here.
        let own = try app("own", "1"), resources = own.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "dev.example.test", "CFBundleExecutable": "t", "CFBundlePackageType": "APPL"] as NSDictionary).write(to: own.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.createDirectory(at: own.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: own.path + "/Contents/MacOS/t")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); p.arguments = ["--force", "--sign", "-", own.path]; p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        let copy = dir.appendingPathComponent("copy.app")
        try FileManager.default.copyItem(at: own, to: copy); XCTAssertTrue(Updater.sameDeveloper(copy, own))
        XCTAssertNil(Updater.team(of: own), "a build without a developer never updates itself")
        try Data("x".utf8).write(to: copy.appendingPathComponent("Contents/Resources/extra.txt")); XCTAssertFalse(Updater.sameDeveloper(copy, own))
        XCTAssertFalse(Updater.sameDeveloper(try app("plain", "1"), a))
    }
}

/// With the real programs, so skipped where they are missing.
@MainActor final class ConvertTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-convert-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func film(_ name: String, _ more: [String] = []) throws -> String {
        guard let f = Convert.find("ffmpeg") else { throw XCTSkip("no ffmpeg") }
        let to = dir.appendingPathComponent(name).path, p = Process()
        p.executableURL = f; p.arguments = ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=2001x1125:rate=60:duration=2", "-f", "lavfi", "-i", "sine=duration=2"] + more + ["-pix_fmt", "yuv444p", "-c:v", "libx264", "-crf", "5", to]
        try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0); return to
    }
    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
    private func failure(_ job: Convert.Job, _ file: String) async -> String? {
        do { _ = try await Convert.shared.run(job, file: file); return nil } catch { return (error as? Convert.Failure)?.text }
    }

    func testVideo() async throws {
        // An odd size, which H.264 refuses, and a name a shell would trip over.
        let file = try film("it's $(a).mov"), before = try Data(contentsOf: URL(fileURLWithPath: file))
        let small = try await Convert.shared.run(.smaller, file: file)
        XCTAssertEqual(small.lastPathComponent, "it's $(a) smaller.mp4"); XCTAssertLessThan(Convert.size(small), before.count)
        let track = try await AVURLAsset(url: small).loadTracks(withMediaType: .video)[0], size = try await track.load(.naturalSize), rate = try await track.load(.nominalFrameRate)
        XCTAssertEqual(size.width, 1920, accuracy: 3, "shown in its own proportions"); XCTAssertEqual(size.height, 1078); XCTAssertEqual(rate, 30, accuracy: 0.5)
        let sound = try await AVURLAsset(url: small).loadTracks(withMediaType: .audio); XCTAssertEqual(sound.count, 1)
        let gif = try await Convert.shared.run(.gif, file: file), src = CGImageSourceCreateWithURL(gif as CFURL, nil)!
        XCTAssertEqual(ImageEdit.size(try Data(contentsOf: gif))?.width, 800); XCTAssertEqual(CGImageSourceGetCount(src), 24, accuracy: 2)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file)), before, "the original stays as it was")
        let again = try await Convert.shared.run(.gif, file: file); XCTAssertEqual(again.lastPathComponent, "it's $(a) 2.gif")
        let already = await failure(.smaller, small.path); XCTAssertTrue(already == nil || already == "it is already small")
        try Data("not a video".utf8).write(to: dir.appendingPathComponent("bad.mp4"))
        let bad = await failure(.smaller, dir.appendingPathComponent("bad.mp4").path); XCTAssertTrue(bad?.hasPrefix("ffmpeg could not do it") == true, bad ?? "")
        XCTAssertFalse(try names().contains("bad smaller.mp4")); XCTAssertNil(Convert.shared.working)
    }
    func testStop() async throws {
        let file = try film("a.mov", ["-t", "2"])
        async let why = failure(.smaller, file)
        while Convert.shared.working == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(150)); Convert.shared.stop()
        let said = await why; XCTAssertEqual(said, "stopped"); XCTAssertEqual(try names(), ["a.mov"])
    }
    func testWebP() async throws {
        guard Convert.find("cwebp") != nil else { throw XCTSkip("no cwebp") }
        let image = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { r in NSColor.systemRed.setFill(); r.fill(); return true }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!, wide = max(rep.pixelsWide, rep.pixelsHigh)
        for (name, type) in [("a.png", NSBitmapImageRep.FileType.png), ("b.jpg", .jpeg), ("c.gif", .gif)] {
            let u = dir.appendingPathComponent(name); try rep.representation(using: type, properties: [:])!.write(to: u)
            XCTAssertTrue(Convert.isPicture(u.path))
            let made = try await Convert.shared.run(.webp, file: u.path), data = try Data(contentsOf: made)
            XCTAssertEqual(made.pathExtension, "webp"); XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WEBP")
            XCTAssertEqual(ImageEdit.size(data).map { max($0.width, $0.height) }, wide)
            XCTAssertFalse(Convert.isPicture(made.path), "no row on what is WebP already")
        }
        XCTAssertEqual(try names(), ["a.png", "a.webp", "b.jpg", "b.webp", "c.gif", "c.webp"])
    }
}
