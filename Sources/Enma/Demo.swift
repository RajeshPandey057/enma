#if DEBUG
import AppKit
import EnmaCore
import SwiftUI

@MainActor enum Demo {
    static func snapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let picture = landscape()
        let png = NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        func ago(_ m: Double) -> Date { Date().addingTimeInterval(-m * 60) }
        let ids = ["Mail": "com.apple.mail", "Safari": "com.apple.Safari", "Preview": "com.apple.Preview", "Xcode": "com.apple.dt.Xcode", "Figma": "com.figma.Desktop",
                   "Terminal": "com.apple.Terminal", "Maps": "com.apple.Maps", "Finder": "com.apple.finder", "Numbers": "com.apple.iWork.Numbers"]
        func text(_ kind: ClipKind, _ s: String, _ app: String, _ m: Double, pinned: Bool = false, secret: Bool = false) -> ClipItem {
            ClipItem(createdAt: ago(m), kind: kind, title: s.components(separatedBy: "\n")[0], text: s, sourceName: app, sourceBundleID: ids[app], pinned: pinned, sensitive: secret)
        }
        let items = [
            text(.text, "Moving the review to Thursday at 3pm. Can you bring the updated floor plan and the two quotes from the builder?", "Mail", 1),
            text(.link, "https://developer.apple.com/documentation/appkit/nspasteboard", "Safari", 4, pinned: true),
            ClipItem(createdAt: ago(9), kind: .image, title: "Image 1200 × 750", sourceName: "Preview", sourceBundleID: ids["Preview"], thumbnail: png),
            text(.code, "func greet(_ name: String) -> String {\n    let hour = Calendar.current.component(.hour, from: .now)\n    return hour < 12 ? \"Good morning, \\(name)\" : \"Hello, \\(name)\"\n}", "Xcode", 15),
            text(.color, "#E8734A", "Figma", 22),
            text(.text, "sample-secret", "Terminal", 30, secret: true),
            text(.text, "14 Harbour Street, Bristol", "Maps", 48),
        ]
        // Real files in a temporary folder, to exercise the same loading path as the app.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("enma-demo/my-app/src")
        try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("components"), withIntermediateDirectories: true)
        let ts = tmp.appendingPathComponent("server.ts"), pdf = tmp.appendingPathComponent("plan.pdf"), pic = tmp.appendingPathComponent("hero.png")
        try? Data("import { serve } from \"./http\"\n\n// Start on the port from the environment\nconst port = Number(process.env.PORT ?? 3000)\n\nexport async function main() {\n  const app = await serve({ port })\n  console.log(`Listening on ${port}`)\n  return app\n}\n".utf8).write(to: ts)
        try? png.write(to: pic)
        let page = NSTextField(labelWithString: "Floor plan\n\nKitchen 4.2 m × 3.1 m\nLiving room 5.6 m × 4.0 m")
        page.font = .systemFont(ofSize: 24); page.frame = NSRect(x: 0, y: 0, width: 500, height: 640)
        try? page.dataWithPDF(inside: page.bounds).write(to: pdf)
        func file(_ u: URL, _ m: Double) -> ClipItem { ClipItem(createdAt: ago(m), kind: .file, title: u.lastPathComponent, sourceName: "Finder", sourceBundleID: ids["Finder"], filePaths: [u.path]) }
        var files = [file(ts, 1), file(tmp, 2), file(pdf, 3), file(pic, 5)] + items
        // Optional, because no movie ships with the project.
        let movie = ProcessInfo.processInfo.environment["ENMA_DEMO_MOVIE"]
        if let movie { files.insert(file(URL(fileURLWithPath: movie), 6), at: 4) }
        let numbers = ["1,240.00", "310.50", "89", "42", "18.25"].enumerated().map { text(.text, $1, "Numbers", Double($0 + 1)) } + items

        let md = "# Release notes\n\nShipped **smart paste** and [snippets](https://example.com).\n\n- Works in Slack\n- Works in Mail"
        let notes = [text(.text, md, "Xcode", 1)] + items
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("enma-demo/store")
        let vault = Vault(key: .init(size: .bits256))
        guard let store = try? HistoryStore(directory: scratch, vault: vault) else { return }
        let snippets = SnippetStore(file: SnippetFile(directory: scratch, vault: vault))
        snippets.all = [Snippet(name: "Sign-off", text: "Thanks,\nSam"), Snippet(name: "Standup", text: "{date}: yesterday I "),
                        Snippet(name: "Address", text: "14 Harbour Street, Bristol")]
        let prefs = Preferences(url: scratch.appendingPathComponent("config"))
        let paster = Paster(store: store, monitor: ClipboardMonitor(store: store, prefs: prefs), prefs: prefs)
        let builder = ActionBuilder(store: store, snippets: snippets, paster: paster, prefs: prefs)
        typealias State = (name: String, cards: [ClipItem], index: Int, query: String?, large: Bool, marked: Int, pane: RingMachine.Pane)
        var states: [State] = [
            ("list", items, 0, nil, false, 0, .list), ("files", files, 0, nil, false, 0, .list), ("marked", numbers, 4, nil, false, 5, .list),
            ("numbers-tools", numbers, 4, nil, false, 5, .tools), ("numbers-details", numbers, 4, nil, false, 5, .details),
            ("text-tools", items, 0, nil, false, 0, .tools), ("file-tools", files, 0, nil, false, 0, .tools), ("color-tools", items, 4, nil, false, 0, .tools),
            ("snippets", items, 0, nil, false, 0, .snippets), ("markdown", notes, 0, nil, true, 0, .list), ("markdown-tools", notes, 0, nil, false, 0, .tools), ("image-details", items, 2, nil, false, 0, .details), ("image-tools", items, 2, nil, false, 0, .tools), ("ai", items, 0, nil, false, 0, .ai), ("peek", files, 2, nil, false, 0, .list), ("file-code", files, 0, nil, true, 0, .list), ("file-folder", files, 1, nil, true, 0, .list), ("file-pdf", files, 2, nil, true, 0, .list),
            ("file-image", files, 3, nil, true, 0, .list), ("search", items.filter { $0.matches("st") }, 0, "st", false, 0, .list), ("empty", [], 0, nil, false, 0, .list),
        ]
        let build = "Tests failed in \(ts.path):4:7\nSee https://ci.example.com/run/812 and https://docs.example.com/ports"
        var copied = text(.code, "const port = 3000\nawait serve({ port })", "Safari", 1)
        copied.language = "typescript"; copied.page = "https://docs.example.com/serve"
        states += [("dev-tools", [copied] + items, 0, nil, false, 0, .tools), ("dev-details", [copied] + items, 0, nil, false, 0, .details), ("links-tools", [text(.text, build, "Terminal", 1)] + items, 0, nil, false, 0, .tools),
                   ("sum-tools", [text(.text, "20% of 150", "Mail", 1)] + items, 0, nil, false, 0, .tools)]
        let env = "export default {\n  region: 'eu-west-1',\n  token: 'ghp_\(String(repeating: "a1", count: 18))',\n}"
        states += [("secret", [text(.code, env, "Xcode", 1)] + items, 0, nil, false, 0, .list), ("links", [text(.text, build, "Terminal", 1)] + items, 0, nil, false, 0, .list), ("fit", notes, 0, nil, false, 0, .list),
                   ("keys", items, 0, nil, false, 0, .keys)]
        let card = [text(.text, "Jane Doe\nAcme Ltd\n+1 415 555 0132\njane@example.com\n350 Fifth Avenue, New York, NY 10118", "Mail", 1)] + items
        states += [("contact", card, 0, nil, false, 0, .list), ("contact-tools", card, 0, nil, false, 0, .tools), ("contact-details", card, 0, nil, false, 0, .details)]
        // "ENMA_DEMO=list,settings-look" draws only those, in dark mode.
        let only = ProcessInfo.processInfo.environment["ENMA_DEMO"].map { Set($0.split(separator: ",").map(String.init)) }
        func wanted(_ name: String) -> Bool { only?.contains(name) ?? true }
        states = states.filter { wanted($0.name) }
        if movie != nil { states.append(("file-video", files, 4, nil, true, 0, .list)) }
        // Glass only renders on screen, so a backdrop window hides the desktop and gives it something to blur.
        for dark in only == nil ? [true, false] : [true] {
            let area = NSScreen.main!.visibleFrame
            let frame = NSRect(x: area.midX - 460, y: area.midY - 270, width: 920, height: 540)
            let back = window(frame, NSHostingView(rootView: Backdrop(dark: dark)), dark)
            back.orderFrontRegardless()
            // With a window number only that window is taken, so nothing else on the screen can get into the picture.
            func capture(_ name: String, only number: Int? = nil, in frame: NSRect = frame) {
                let t = Process()
                t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                let top = NSScreen.screens[0].frame.maxY - frame.maxY
                t.arguments = ["-x", number.map { "-l\($0)" } ?? "-R\(Int(frame.minX)),\(Int(top)),\(Int(frame.width)),\(Int(frame.height))", dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png").path]
                try? t.run(); t.waitUntilExit()
            }
            for s in states {
                let model = RingModel()
                model.cards = s.cards; model.index = s.index; model.query = s.query; model.enlarged = s.large; model.pane = s.pane
                s.cards.prefix(s.marked).forEach { model.marks.add($0.id) }
                let subjects = s.marked > 0 ? Array(s.cards.prefix(s.marked)) : [model.selected].compactMap { $0 }
                if s.pane == .tools { model.options = builder.tools(subjects) }
                if s.pane == .snippets { model.options = builder.snippetRows() }
                if s.pane == .ai { model.options = builder.aiRows(subjects) }
                model.peek = s.name == "peek"
                if s.name.hasPrefix("markdown") || s.name == "fit" { model.fit = "slack: formatted" }
                if s.name == "markdown" { model.fitted = true }
                if s.name == "secret" { model.secret = "GitHub token"; model.hidingKeys = true; model.fit = "slack: code block" }
                if s.name == "links" { model.links = 2 }
                if s.name == "contact" { model.readable = "split the contact" }
                if s.pane == .keys { model.options = KeyList.rows }
                if s.pane == .details { model.options = builder.details(subjects) }
                if s.large, let item = model.selected {
                    model.targets = OpenTarget.all(for: item)
                    model.facts = builder.facts(item)
                    Task { model.preview = await Preview.full(item, store) ?? .quick(item) }
                }
                model.area = frame.size
                model.shown = true
                let ring = window(frame, NSHostingView(rootView: RingStage(model: model)), dark)
                ring.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(s.large ? 1.2 : 0.5))
                capture(s.name)
                ring.orderOut(nil)
            }
            if wanted("motion") { film(files, dark: dark, frame: frame, area: frame.size, builder: builder, store: store, to: dir.appendingPathComponent("motion-\(dark ? "dark" : "light").mov")) }
            if wanted("pad") {
                let pad = Scratchpad(prefs: prefs, paster: paster, folder: scratch)
                let w = window(NSRect(x: frame.midX - 300, y: frame.midY - 220, width: 600, height: 440), NSHostingView(rootView: pad.demo("# Trip\n\n- [x] book the **train**\n- [ ] pack `charger`\n- [ ] call https://example.com\n\n```ts\nconst nights = 4\n```\n\n> meet at the station\n\nHotel: 4 × 120 + 10% =")), dark)
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                capture("pad")
                pad.editor?.useVim(true)
                for k in ["g", "g", "j", "j", "f", "b", "v", "e", "j", "2"] { pad.editor?.press(k) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                capture("pad-vim")
                w.orderOut(nil)
            }
            func tool(_ name: String, _ size: CGSize, _ view: some View, _ wait: Double = 0.8) {
                guard wanted(name) else { return }
                let w = window(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height), NSHostingView(rootView: view), dark)
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(wait))
                capture(name)
                w.orderOut(nil)
            }
            let queue = CursorQueue(paster: paster)
            queue.start(Parts.split(card[0].text)!.steps, of: card[0])
            tool("parts", CGSize(width: 388, height: 76), QueueView(queue: queue))
            queue.cancel()
            let pipe = PipeModel(input: "pear\napple\nfig\napple", folder: nil)
            pipe.command = "sort | uniq -c"
            if wanted("pipe") { pipe.run() }
            tool("pipe", CGSize(width: 600, height: 360), PipeView(model: pipe), 2)
            let picks = PipeModel(input: #"{"port":3000,"hosts":["a","b"]}"#, folder: nil, saved: ["jq '.hosts[]'"])
            if wanted("pipe-list") { Task { await CommandTools.shared.refresh(); picks.toolsFound() } }
            tool("pipe-list", CGSize(width: 600, height: 360), PipeView(model: picks), 3)
            let linesPick = PipeModel(input: "pear\napple\nsee https://a.com", folder: nil)
            tool("pipe-lines", CGSize(width: 600, height: 360), PipeView(model: linesPick))
            let ask = PipeModel(input: "a: 1\nb: 2\n", folder: nil)
            ask.choose(.init(title: "YAML to JSON", command: "yq -M -o=json .", note: "", missing: "yq"))
            tool("pipe-offer", CGSize(width: 600, height: 360), PipeView(model: ask))
            let said = AssistantAnswer(title: "Slack ready", shortened: false)
            said.text = "Hi Sam, the review moves to Thursday at 3pm. Could you bring the updated floor plan and the two quotes?"; said.done = true
            tool("answer", CGSize(width: 560, height: 320), AssistantView(answer: said))
            let example = ExampleModel(["Ann Lee <ann@example.com>", "Bo Chan <bo@example.com>", "Cy Diaz <cy@example.org>", "Unknown"])
            if wanted("example") { example.write(0, "Lee, Ann") }
            tool("example", CGSize(width: 680, height: 400), ExampleView(model: example), 1.2)
            tool("trail", CGSize(width: 620, height: 460), TrailView(model: TrailModel(files + [text(.text, "Kitchen 4.2 m × 3.1 m", "Preview", 200), text(.link, "https://example.com/builders", "Safari", 210)])))
            for name in ["Dracula", "Gruvbox Light", "Catppuccin Mocha", "clear", "none"] where wanted("theme-\(name)") {
                if let b = Look.Blur(rawValue: name) { prefs.look.theme = "system"; prefs.look.blur = b } else { prefs.look.theme = name }
                let model = RingModel()
                model.cards = files; model.area = frame.size; model.enlarged = true; model.shown = true
                model.targets = OpenTarget.all(for: files[0]); model.facts = builder.facts(files[0])
                Task { model.preview = await Preview.full(files[0], store) ?? .quick(files[0]) }
                let w = window(frame, NSHostingView(rootView: RingStage(model: model)), prefs.look.palettes.isDark ?? dark)
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(1.2))
                capture("theme-\(name)")
                w.orderOut(nil)
            }
            prefs.look.blur = .glass
            if ProcessInfo.processInfo.environment["ENMA_USAGE_NOTICE"] != nil { Usage.shared = Usage(key: "phc_demo", defaults: UserDefaults(suiteName: "enma-demo")!, post: { _ in false }) }
            if wanted("usage-question") {
                let a = AppDelegate.usageQuestion()
                a.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                // An alert draws itself only while it runs, and only on the screen.
                let t = Timer(timeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { a.window.level = NSWindow.Level(back.level.rawValue + 1); CATransaction.flush(); usleep(300_000); capture("usage-question", in: a.window.frame); NSApp.abortModal() } }
                RunLoop.main.add(t, forMode: .modalPanel)
                a.runModal(); a.window.orderOut(nil)
            }
            for page in SettingsView.Page.allCases where wanted("settings-\(page.rawValue)") {
                let size = SettingsView.size
                let w = window(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
                               NSHostingView(rootView: SettingsView(prefs: prefs, snippets: snippets, updater: Updater(), canUpdate: true, installUpdate: {}, clear: {}, importMaccy: { "" }, quit: {}, page: page)), dark)
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                capture("settings-\(page.rawValue)", only: w.windowNumber)
                w.orderOut(nil)
            }
            back.orderOut(nil)
        }
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("enma-demo"))
    }

    /// A short recording of the ring opening, moving, previewing and showing its tools.
    private static func film(_ cards: [ClipItem], dark: Bool, frame: NSRect, area: CGSize, builder: ActionBuilder, store: HistoryStore, to url: URL) {
        let model = RingModel()
        model.cards = cards
        model.area = area
        let ring = window(frame, NSHostingView(rootView: RingStage(model: model)), dark)
        func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func preview() {
            guard let item = model.selected else { return }
            model.facts = builder.facts(item)
            model.targets = OpenTarget.all(for: item)
            Task { model.preview = await Preview.full(item, store) ?? .quick(item) }
        }
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        t.arguments = ["-x", "-v", "-V", "7", "-R\(Int(frame.minX)),\(Int(NSScreen.screens[0].frame.maxY - frame.maxY)),920,540", url.path]
        try? t.run()
        pause(1.5)
        ring.orderFrontRegardless()
        model.shown = true
        pause(0.8)
        for i in 1...3 { model.index = i; pause(0.22) }
        pause(0.4)
        preview(); model.enlarged = true
        pause(1)
        model.index = 0; preview()
        pause(0.8)
        if let item = model.selected { model.options = builder.tools([item]); model.pane = .tools }
        for i in 1...3 { model.option = i; pause(0.22) }
        pause(0.5)
        model.pane = .list; model.enlarged = false
        t.waitUntilExit()
        ring.orderOut(nil)
    }

    private static func window(_ frame: NSRect, _ view: NSView, _ dark: Bool) -> NSWindow {
        let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = .popUpMenu
        w.isOpaque = false
        w.backgroundColor = .clear
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = view
        w.setFrame(frame, display: true)
        return w
    }

    /// Half busy text and half strong colour: the two hard cases for legibility on glass. ENMA_CALM gives a quiet one, for the README.
    private struct Backdrop: View {
        let dark: Bool
        var body: some View {
            if ProcessInfo.processInfo.environment["ENMA_CALM"] != nil {
                LinearGradient(colors: [Color(red: 0.09, green: 0.30, blue: 0.22), Color(red: 0.04, green: 0.10, blue: 0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
            } else { hard }
        }
        private var hard: some View {
            HStack(spacing: 0) {
                Text(String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 60)).font(.system(size: 14)).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(dark ? Color.black : .white)
                LinearGradient(colors: [.orange, .pink, .indigo, .teal], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private static func landscape() -> NSImage {
        NSImage(size: NSSize(width: 1200, height: 750), flipped: false) { r in
            NSGradient(colors: [.init(red: 0.98, green: 0.72, blue: 0.45, alpha: 1), .init(red: 0.45, green: 0.35, blue: 0.55, alpha: 1)])!.draw(in: r, angle: 90)
            for (i, h) in [330.0, 230, 130].enumerated() {
                let p = NSBezierPath()
                p.move(to: .zero)
                for x in stride(from: 0.0, through: 1200, by: 20) { p.line(to: NSPoint(x: x, y: h + 60 * sin(x / (110 + Double(i) * 40) + Double(i) * 2))) }
                p.line(to: NSPoint(x: 1200, y: 0)); p.close()
                NSColor(red: 0.35 - Double(i) * 0.1, green: 0.27 - Double(i) * 0.07, blue: 0.42 - Double(i) * 0.1, alpha: 1).setFill()
                p.fill()
            }
            return true
        }
    }
}
#endif
