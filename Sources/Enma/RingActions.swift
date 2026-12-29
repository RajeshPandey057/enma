import AppKit
import EnmaCore
import UniformTypeIdentifiers

/// One row in the tools or details list.
struct RingAction {
    enum Outcome { case text(String), payload(ClipPayload), parts([ClipPayload]), ask(Assistant.Job, Assistant.Input), askAndPaste(Assistant.Job, Assistant.Input), tool(RingTool), type(String), oneByOne([Part], ClipItem), converted([URL], String), ready(URL, String), message(String), reveal(String), done, failed }
    var icon: String?
    let title: String
    let preview: String
    let run: @MainActor () async -> Outcome

    init(_ title: String, preview: String = "", run: @escaping @MainActor () async -> Outcome) {
        self.title = title; self.preview = preview; self.run = run
    }
    func symbol(in pane: RingMachine.Pane) -> String {
        if let icon { return icon }
        if pane == .snippets { return "text.quote" }
        return switch title {
        case "Add", "Total": "plus"
        case "Subtract": "minus"
        case "Multiply": "multiply"
        case "Divide": "divide"
        case "Average", "Median": "chart.bar"
        case "Smallest": "arrow.down.to.line"
        case "Largest": "arrow.up.to.line"
        case "Count", "Characters", "Words", "Lines": "number"
        case "Paste as plain text": "textformat"
        case "Paste formatted": "bold.italic.underline"
        case "Without Markdown marks": "asterisk"
        case "Table for spreadsheets", "Markdown table": "tablecells"
        case "Type": "doc.text.magnifyingglass"
        case "Dimensions": "aspectratio"
        case "Copied": "doc.on.doc"
        case "Last pasted": "arrow.down.doc"
        case "Text in picture": "text.viewfinder"
        case "UPPERCASE": "textformat.size.larger"
        case "lowercase": "textformat.size.smaller"
        case "Title Case", "Sentence case", "camelCase", "snake_case", "kebab-case": "character.cursor.ibeam"
        case "Join with commas", "Join with spaces", "One line": "arrow.right.to.line"
        case "Bullet list": "list.bullet"
        case "Sort lines": "arrow.up.arrow.down"
        case "Remove duplicate lines": "minus.circle"
        case "Trim spaces": "scissors"
        case "Remove tracking": "eye.slash"
        case "Markdown link", "Decode": "link"
        case "Format JSON", "Compact JSON": "curlybraces"
        case "Save as snippet": "plus.square"
        case "Folder path": "folder"
        case "Payload", "Header": "curlybraces"
        case "Expires", "Expired", "Issued", "Valid from", "Signed in", "Local time", "UTC", "When", "ISO 8601", "Unix time", "Unix milliseconds", "ISO 8601 in UTC", "Unix time, if in UTC": "clock"
        case "Signature": "signature"
        case "Hash", "SHA-256", "Kind of ID": "number"
        case "Base64 decoded", "Hex as text", "URL decoded", "Unescaped", "HTML decoded", "Contains": "lock.open"
        case "Path for terminal": "terminal"
        case "File contents": "doc.text"
        case "Text in image": "text.viewfinder"
        case "Show in Finder": "arrow.up.forward.square"
        case "Size": "internaldrive"
        case "Language": "chevron.left.forwardslash.chevron.right"
        case "Page": "globe"
        case "From file": "doc.text"
        case "Modified": "calendar"
        default: pane == .details ? "info.circle" : "wand.and.sparkles"
        }
    }
    init(_ field: Field) { self.init(field.name, preview: field.value) { .text(field.value) } }
    init(_ part: Part) { self.init(part.name, preview: part.hidden ? "••••••" : part.value) { .text(part.value) } }
}

@MainActor struct ActionBuilder {
    let store: HistoryStore
    let snippets: SnippetStore
    let paster: Paster
    let prefs: Preferences
    /// What the ring shows is what its tools work on.
    var hidingKeys = false
    var context: FrontContext { paster.context }
    private let contentsLimit = 1_000_000

    func text(_ item: ClipItem) -> String { paster.text(item) }

    /// What an item is and where it has been.
    func facts(_ item: ClipItem) -> [Field] {
        func when(_ d: Date, _ app: String?) -> String {
            d.formatted(date: Calendar.current.isDateInToday(d) ? .omitted : .abbreviated, time: .shortened) + (app.map { " \($0)" } ?? "")
        }
        var out: [Field] = []
        let size = Field("Size", ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
        switch item.kind {
        case .file: out = fileFields(item.filePaths).filter { !["Path", "Name"].contains($0.name) }
        case .image:
            out = [Field("Type", "Image"), Field("Dimensions", item.title.replacingOccurrences(of: "Image ", with: "") + " px"), size]
            if let t = item.imageText, !t.isEmpty { out.append(Field("Words", "\(TextStats(t).words)")) }
        case .pdf: out = [Field("Type", "PDF"), size]
        default:
            if item.sensitive { out = [Field("Type", item.password == true ? "Password" : "Likely password or code")]; break }
            let s = text(item), n = TextStats(s)
            let format = TextFormat.of(s)
            out = [Field("Type", (item.kind == .code && format == .plain ? .code : format).label), Field("Words", n.words.formatted()), Field("Characters", n.characters.formatted()), Field("Lines", n.lines.formatted()), size]
        }
        if let l = item.language { out.append(Field("Language", l)) }
        if let f = item.file { out.append(Field("From file", f + (item.fileLine.map { ":\($0)" } ?? ""))) }
        if let p = item.page { out.append(Field("Page", p)) }
        out.append(Field("Copied", when(item.createdAt, item.sourceName.map { "from \($0)" })))
        if let d = item.lastPastedAt { out.append(Field("Last pasted", when(d, item.lastPastedApp.map { "into \($0)" }))) }
        return out
    }

    func aiRows(_ items: [ClipItem]) -> [RingAction] {
        if let why = Assistant.unavailable { return [row("Not available", "exclamationmark.triangle", why) { .failed }] + promptRow(items) + agentRows(items) }
        guard !items.contains(where: \.sensitive), let first = items.first else { return [] }
        let isImage = items.count == 1 && (first.kind == .image || (first.kind == .file && first.filePaths.first.map(FileKind.of) == .image))
        let words = items.count == 1 && first.kind == .file ? FileKind.readText(first.filePaths[0], limit: Assistant.textLimit + 1) ?? "" : items.map(text).joined(separator: "\n")
        // Theirs first, then the ready-made ones.
        let mine = isImage || !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? prefs.prompts.filter { $0.line != nil }.map { p in (Assistant.Job(title: p.name, symbol: p.direct ? "bolt" : "text.bubble", instruction: p.instruction + " Return only the result."), p.instruction, p.direct) } : []
        return (mine + Assistant.jobs(for: first, text: isImage ? "" : words).map { ($0, "", false) }).map { job, about, direct in
            row(job.title, job.symbol, about) { [store] in
                guard isImage else { return direct ? .askAndPaste(job, .text(words)) : .ask(job, .text(words)) }
                let data = first.kind == .image ? store.payload(for: first.id)?.first(PasteType.png) : try? Data(contentsOf: URL(fileURLWithPath: first.filePaths[0]))
                guard let data, let image = NSBitmapImageRep(data: data)?.cgImage else { return .failed }
                return direct ? .askAndPaste(job, .image(image, first.imageText ?? "")) : .ask(job, .image(image, first.imageText ?? ""))
            }
        } + promptRow(items) + agentRows(items)
    }

    /// Everything chosen as one message for any AI chat. Pictures follow as pastes of their own.
    func promptRow(_ items: [ClipItem]) -> [RingAction] {
        guard !items.isEmpty, !items.contains(where: \.sensitive) else { return [] }
        func make(_ title: String, _ about: String, mentions: Bool) -> RingAction {
            row(title, mentions ? "at" : "text.badge.plus", about) { [store] in
                var parts: [ContextPack.Part] = [], attached: [ClipPayload] = []
                for i in items {
                    switch i.kind {
                    case .image, .pdf:
                        guard let p = store.payload(for: i.id) else { return .failed }
                        attached.append(p); parts.append(.init(item: i, body: ""))
                    case .file:
                        for f in i.filePaths {
                            if mentions { parts.append(.init(item: i, body: PasteFit.mentions([f]).trimmingCharacters(in: .whitespaces))); continue }
                            let size = (try? FileManager.default.attributesOfItem(atPath: f)[.size] as? Int) ?? .max
                            let words = FileKind.of(f) == .text && size <= 100_000 ? FileKind.readText(f, limit: 100_000) : nil
                            parts.append(.init(item: i, body: words ?? f, file: words == nil ? nil : f))
                        }
                    default: parts.append(.init(item: i, body: text(i)))
                    }
                }
                return .parts([ClipReader.text(ContextPack.text(parts))] + attached)
            }
        }
        let count = items.count == 1 ? "" : "\(items.count) items, "
        guard items.contains(where: { $0.kind == .file }) else { return [make("Paste as a prompt", count + "with source, keys left out", mentions: false)] }
        return [make("Prompt with @mentions", count + "for an AI that can open your files", mentions: true), make("Prompt with contents", count + "file text included, keys left out", mentions: false)]
    }

    /// Saved commands, and the two tools that open a window.
    private func toolRows(_ items: [ClipItem], _ joined: String) -> [RingAction] {
        var out = prefs.pipes.map { command in
            row("| " + command, "terminal", "Runs it and pastes the result") { [context] in
                let r = await ShellCommand().run(command, input: joined, paths: items.flatMap(\.filePaths), in: context.folders.first)
                if let s = r.text, !s.isEmpty, !r.timedOut, !r.cut, r.status == 0 { return .text(s) }
                return .message(r.problem?.components(separatedBy: "\n").last ?? "the command printed nothing")
            }
        }
        if ToolPanels.refusal(.example, items, text) == nil { out.append(row("Teach by example…", "wand.and.rays", "Change one line, the rest follow") { .tool(.example) }) }
        out.append(row("Run a command on it…", "terminal", "See the result before pasting") { .tool(.pipe) })
        return out
    }

    func row(_ title: String, _ icon: String, _ preview: String, _ run: @escaping @MainActor () async -> RingAction.Outcome) -> RingAction {
        var a = RingAction(title, preview: preview, run: run)
        a.icon = icon
        return a
    }

    /// A row of numbers can be added up even when one looks like a code. A real password, or one hidden item alone, never shows its digits.
    private func numbers(_ items: [ClipItem], _ texts: [String]) -> [Decimal]? {
        guard !items.contains(where: { $0.password == true }), items.count > 1 || !items.contains(where: \.sensitive) else { return nil }
        return Numbers.values(in: texts)
    }

    private static func see(_ secret: String, asking: Bool) async -> RingAction.Outcome {
        guard asking else { return .reveal(secret) }
        return switch await Owner.ask("show this password") {
        case .yes: .reveal(secret)
        case .no: .message("not shown")
        case .unavailable: .message("not shown, this Mac has no Touch ID or password set up")
        }
    }

    func details(_ items: [ClipItem]) -> [RingAction] {
        let texts = items.map(text)
        // A login token is masked in the list, but pressing D on it asks to read it. A real password shows nothing yet.
        let read = items.count == 1 && items[0].password != true ? Decode.read(texts[0])?.fields.map(RingAction.init) ?? [] : []
        if items.contains(where: \.sensitive), numbers(items, texts) == nil {
            guard items.count == 1 else { return read }
            // Pasting comes first, so nobody sees a password by letting go too early.
            return read + [row("Paste it", "key", "••••••") { [paster, store] in store.payload(for: items[0].id).map { .payload($0) } ?? .text(paster.text(items[0])) },
                           row("See it", "eye", prefs.askToSee ? "With Touch ID, for 10 seconds" : "Shows it for 10 seconds, and not in screen sharing") { [prefs] in await Self.see(texts[0], asking: prefs.askToSee) }] + facts(items[0]).map(RingAction.init)
        }
        if !items.isEmpty, items.allSatisfy({ $0.kind == .file }) {
            return pathRows(items.flatMap(\.filePaths)) + (items.count == 1 ? facts(items[0]).map(RingAction.init) : [])
        }
        if items.count == 1, let item = items.first {
            if item.kind == .image || item.kind == .pdf {
                let found = item.imageText.flatMap { $0.isEmpty ? nil : Field("Text in picture", $0) }
                return (facts(item) + [found].compactMap { $0 }).map(RingAction.init)
            }
        }
        let found = Details.fields(texts: texts.filter { !$0.isEmpty })
        guard items.count == 1, let item = items.first else { return found.map(RingAction.init) }
        let split = Parts.split(texts[0], code: item.kind == .code)?.all ?? []
        // A hidden piece must not show up again in another row.
        let rest = found.filter { f in !["Words", "Characters"].contains(f.name) && !split.contains { $0.value == f.value || ($0.hidden && f.value.contains($0.value)) } }
        return read + split.map(RingAction.init) + (rest + facts(item)).map(RingAction.init)
    }

    /// What R pastes one after another when only one text is chosen.
    func pieces(_ items: [ClipItem]) -> [Part]? {
        guard items.count == 1, let item = items.first, !item.sensitive, ![.image, .pdf, .file].contains(item.kind) else { return nil }
        let s = text(item)
        return (Parts.split(s, code: item.kind == .code) ?? Parts.lines(s)).map(\.steps).flatMap { $0.count > 1 ? $0 : nil }
    }

    func snippetRows() -> [RingAction] {
        snippets.all.map { s in
            RingAction(s.name, preview: s.text) { .text(s.expanded(clipboard: NSPasteboard.general.string(forType: .string))) }
        }
    }

    func tools(_ items: [ClipItem]) -> [RingAction] {
        guard let first = items.first else { return [] }
        let texts = items.map { paster.words($0, hidingKeys: hidingKeys) }
        // A password can only be pasted or typed. This comes before pictures too, which would be read for words.
        guard !items.contains(where: { $0.password == true }) else {
            let whole = texts.joined(separator: "\n")
            return [RingAction("Paste as plain text", preview: "••••••") { .text(whole) }] + typed(whole)
        }
        var out = (numbers(items, texts).map(Numbers.results) ?? []).map(RingAction.init)
        let paths = items.flatMap(\.filePaths)

        if items.allSatisfy({ $0.kind == .file }) { return fileTools(paths) + toolRows(items, paths.joined(separator: "\n")).filter { $0.title != "Teach by example…" } }
        if items.count == 1, first.kind == .image {
            let load = { [store] in store.payload(for: first.id)?.first(PasteType.png) }
            return [ocr(load), saved(first, load(), "png")] + imageTools(load, longest: first.title.split { !$0.isNumber }.compactMap { Int($0) }.max() ?? 0)
                + webp([]) { load() } + sending({ load().flatMap(NSImage.init(data:)).map { [$0] } ?? [] }, reminders: false) + shortcuts(picture: true) { load().map(Shortcuts.Input.picture) }
        }
        if items.count > 1, !out.isEmpty || items.contains(where: { [.image, .pdf, .file, .code].contains($0.kind) }) { out += promptRow(items) }
        guard items.allSatisfy({ ![.image, .pdf].contains($0.kind) }) else { return out }

        let joined = texts.joined(separator: "\n")
        guard !items.contains(where: \.sensitive) else {
            out.append(RingAction("Paste as plain text", preview: "••••••") { .text(joined) })
            return out + typed(joined)
        }
        func add(_ title: String, _ value: String) { out.append(RingAction(title, preview: String(value.prefix(300))) { .text(value) }) }
        if items.count == 1, let answer = Calc.answer(joined) {
            out.append(row("Answer", "equal", answer) { .text(answer) })
            out.append(row("Sum and answer", "equal.square", "\(joined.trimmingCharacters(in: CharacterSet(charactersIn: "= \n"))) = \(answer)") { .text("\(joined.trimmingCharacters(in: CharacterSet(charactersIn: "= \n"))) = \(answer)") })
        }
        if items.count > 1 || first.kind != .color { add("Paste as plain text", joined) }
        if items.count == 1, let steps = Parts.split(text(first), code: first.kind == .code)?.steps, steps.count > 1 {
            out.append(row("Paste part by part", "list.number", steps[0].name == "Item 1" ? "\(steps.count) items, without the list marks" : steps.map { $0.name.lowercased() }.joined(separator: ", ")) { .oneByOne(steps, first) })
        }
        out += references(joined)
        // For code these matter more than changing its letters.
        let dev = devRows(items, joined), devFirst = first.kind == .code || first.page != nil || first.file != nil
        if devFirst { out += dev }
        if TextFormat.of(joined) == .markdown, let html = Markdown.html(joined) {
            out.append(RingAction("Paste formatted", preview: "Headings, lists and links, in any app") { [paster] in .payload(paster.payload(.html(html, plain: joined))) })
        }
        if items.count > 1 {
            add("Join with commas", texts.joined(separator: ", "))
            add("Join with spaces", texts.joined(separator: " "))
            add("Bullet list", texts.map { "- \($0)" }.joined(separator: "\n"))
        }
        // Rows show a sample. The whole text is only converted when the row is chosen.
        let sample = joined.count > 2000 ? String(joined.prefix(300)) : joined
        for tool in Transforms.tools(for: joined) {
            out.append(RingAction(tool.title, preview: String(tool.apply(sample).prefix(300))) { .text(tool.apply(joined)) })
        }
        if first.kind != .code, let steps = pieces(items), steps[0].name == "Line 1" {
            out.append(row("Paste line by line", "list.number", "\(steps.count) lines, one per field") { .oneByOne(steps, first) })
        }
        if !devFirst { out += dev }
        out += toolRows(items, joined) + typed(joined)
        out.append(saved(items.count == 1 ? first : nil, Data(joined.utf8), Fence.fileExtension(items.count == 1 ? first.language : nil)))
        out.append(RingAction("Save as snippet", preview: "Paste it any time with S") { [snippets] in snippets.add(joined); return .done })
        out += sending({ [joined as NSString] }, reminders: true) + shortcuts(picture: false) { .text(joined) }
        return out
    }

    /// For bank pages and remote desktops, which refuse a paste.
    private func typed(_ s: String) -> [RingAction] {
        guard !s.isEmpty, s.count <= Typist.most else { return [] }
        return [row("Type it, key by key", "keyboard", s.contains(where: \.isNewline) ? "Presses return at each line end" : "Where pasting is blocked") { .type(s) }]
    }

    private func saved(_ item: ClipItem?, _ data: Data?, _ ext: String) -> RingAction {
        row("Save as a file", "square.and.arrow.down", "In Downloads") {
            guard let data, let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return .failed }
            let u = SaveName.free(SaveName.make(item?.kind == .image ? "" : item?.title ?? "", ext), in: folder)
            do { try data.write(to: u, options: .withoutOverwriting) } catch { return .message("could not save it in Downloads") }
            return .message("saved \(u.lastPathComponent)")
        }
    }

    /// What a file can be pasted as, with one line for each file. What letting go already pastes is left out, except the path.
    private func pathRows(_ paths: [String]) -> [RingAction] {
        func each(_ title: String, _ icon: String, _ f: (NSString) -> String) -> RingAction? {
            let v = paths.map { f($0 as NSString) }
            // A folder or a file such as "Makefile" has no extension.
            guard !v.contains("") else { return nil }
            return row(title, icon, v.joined(separator: "\n")) { .text(v.joined(separator: "\n")) }
        }
        let rows = [
            each("Path", "point.topleft.down.to.point.bottomright.curvepath") { $0 as String },
            each("Name", "textformat") { $0.lastPathComponent },
            paths.contains { !($0 as NSString).pathExtension.isEmpty } ? each("Name without extension", "textformat.alt") { ($0.lastPathComponent as NSString).deletingPathExtension } : nil,
            each("Extension", "puzzlepiece.extension") { $0.pathExtension },
            each("Folder", "folder") { ($0.deletingLastPathComponent as NSString).lastPathComponent },
            each("Folder path", "folder.badge.gearshape") { $0.deletingLastPathComponent },
        ].compactMap { $0 }
        return prefs.filesAsPath ? [fileRow(paths)] + rows : rows
    }

    private func fileRow(_ paths: [String]) -> RingAction {
        row(paths.count == 1 ? "File" : "Files", "doc", paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")) { .payload(ClipReader.files(paths)) }
    }

    private func fileTools(_ paths: [String]) -> [RingAction] {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        // The path and its parts are under D.
        var out = [
            row("Paste as @mention", "at", PasteFit.mentions(paths)) { .text(PasteFit.mentions(paths)) },
            RingAction("Path for terminal", preview: paths.map(PasteFit.shellQuoted).joined(separator: " ")) { .text(paths.map(PasteFit.shellQuoted).joined(separator: " ")) },
        ]
        out += compareFiles(paths)
        if paths.allSatisfy(Convert.isPicture) { out += webp(paths) { nil } }
        if paths.count == 1, let path = paths.first, Convert.isMovie(path) { out += [video(.smaller, path), video(.gif, path)].compactMap { $0 } }
        if paths.count == 1, let path = paths.first {
            let kind = FileKind.of(path)
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            if kind == .text, size <= contentsLimit {
                out.append(RingAction("File contents", preview: FileKind.readText(path, limit: 300) ?? "") {
                    FileKind.readText(path, limit: contentsLimit).map(RingAction.Outcome.text) ?? .failed
                })
            }
            if kind == .image {
                let load = { try? Data(contentsOf: urls[0]) }
                out.append(ocr(load))
                out += imageTools(load, longest: load().flatMap(ImageEdit.size).map { max($0.width, $0.height) } ?? 0)
            }
            if kind != .folder { out += shortcuts(picture: kind == .image) { .file(urls[0]) } }
        }
        out.append(RingAction("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls); return .done })
        return out
    }

    /// Pastes an edited copy. The item, or the file it came from, is left as it was.
    private func imageTools(_ load: @escaping @MainActor () -> Data?, longest: Int) -> [RingAction] {
        func edit(_ title: String, _ icon: String, _ preview: String, _ change: @escaping @Sendable (Data) -> Data?) -> RingAction {
            row(title, icon, preview) {
                guard let data = load() else { return .failed }
                let png = await Task.detached(priority: .userInitiated) { change(data) }.value
                return png.map { .payload(ClipPayload(items: [[PasteType.png: $0]])) } ?? .failed
            }
        }
        var out = [edit("Remove background", "person.and.background.dotted", "Keeps the main subject") { ImageEdit.removeBackground($0) }]
        if longest > 1 { out.append(edit("Half size", "arrow.down.right.and.arrow.up.left", "Longest side \(longest / 2) px") { ImageEdit.resize($0, longestSide: longest / 2) }) }
        for side in [1920, 1080, 512] where longest > side {
            out.append(edit("Fit \(side) px", "arrow.down.right.and.arrow.up.left", "Longest side \(side) px") { ImageEdit.resize($0, longestSide: side) })
        }
        out.append(edit("Rotate right", "rotate.right", "") { ImageEdit.rotateRight($0) })
        return out
    }

    /// Hidden where it can never work: without the program, and without Homebrew to get it.
    private func canOffer(_ job: Convert.Job) -> Bool { CommandTools.shared.brew != nil || Convert.find(job == .webp ? "cwebp" : "ffmpeg") != nil }

    /// Pictures take a moment, so the new files are pasted at once.
    private func webp(_ paths: [String], _ load: @escaping @MainActor () -> Data?) -> [RingAction] {
        guard canOffer(.webp) else { return [] }
        return [row(Convert.Job.webp.title, Convert.Job.webp.icon, Convert.Job.webp.about + (paths.isEmpty ? ", saved in Downloads" : ", saved beside the original")) {
            do {
                if paths.isEmpty {
                    guard let data = load() else { return .failed }
                    let u = try await Convert.shared.run(picture: data)
                    return .converted([u], Convert.report(u, was: data.count))
                }
                var made: [URL] = []
                for p in paths { made.append(try await Convert.shared.run(.webp, file: p)) }
                let was = paths.reduce(0) { $0 + Convert.size(URL(fileURLWithPath: $1)) }
                return .converted(made, made.count == 1 ? Convert.report(made[0], was: was) : "\(made.count) WebP files made")
            } catch { return .message((error as? Convert.Failure)?.text ?? error.localizedDescription) }
        }]
    }

    private func video(_ job: Convert.Job, _ path: String) -> RingAction? {
        guard canOffer(job) else { return nil }
        return row(job.title, job.icon, job.about) {
            do {
                let u = try await Convert.shared.run(job, file: path)
                return .ready(u, Convert.report(u, was: job == .smaller ? Convert.size(URL(fileURLWithPath: path)) : 0))
            } catch { return .message((error as? Convert.Failure)?.text ?? error.localizedDescription) }
        }
    }

    /// macOS shows its own small window to confirm.
    private func sending(_ items: @escaping @MainActor () -> [Any], reminders: Bool) -> [RingAction] {
        var out: [RingAction] = []
        for (title, icon, id) in [("Save to Notes", "note.text", "com.apple.Notes.SharingExtension"), ("Add to Reminders", "checklist", "com.apple.reminders.sharingextension")]
        where reminders || title == "Save to Notes" {
            guard let service = NSSharingService(named: .init(id)) else { continue }
            out.append(row(title, icon, "") {
                let things = items()
                guard !things.isEmpty, service.canPerform(withItems: things) else { return .failed }
                NSApp.activate(ignoringOtherApps: true)
                service.perform(withItems: things)
                return .done
            })
        }
        return out
    }

    /// Shortcuts the user added in Settings, each for the kind of item it was tried with.
    private func shortcuts(picture: Bool, _ load: @escaping @MainActor () -> Shortcuts.Input?) -> [RingAction] {
        (picture ? prefs.pictureShortcuts : prefs.shortcuts).map { name in
            row(name, "square.2.layers.3d", "Shortcut") {
                guard let input = load() else { return .failed }
                return await Shortcuts.run(name, input).map(RingAction.Outcome.payload) ?? .message("\(name) gave nothing back")
            }
        }
    }

    private func ocr(_ load: @escaping @MainActor () -> Data?) -> RingAction {
        RingAction("Text in image", preview: "Reads the text and pastes it") {
            guard let data = load() else { return .failed }
            let text = await Task.detached(priority: .userInitiated) { Transforms.recognizeText(in: data) }.value
            return text.map(RingAction.Outcome.text) ?? .failed
        }
    }

    private func fileFields(_ paths: [String]) -> [Field] {
        let fm = FileManager.default
        if paths.count > 1 { return [Field("Files", "\(paths.count)")] + paths.map { Field(($0 as NSString).lastPathComponent, $0) } }
        guard let path = paths.first else { return [] }
        var out = [Field("Path", path), Field("Name", (path as NSString).lastPathComponent)]
        guard let a = try? fm.attributesOfItem(atPath: path) else { return out + [Field("Status", "Moved or deleted")] }
        if FileKind.of(path) == .folder {
            out.append(Field("Items", "\((try? fm.contentsOfDirectory(atPath: path).count) ?? 0)"))
        } else if let size = a[.size] as? Int64 {
            out.append(Field("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        }
        if let d = a[.modificationDate] as? Date { out.append(Field("Modified", d.formatted(date: .abbreviated, time: .shortened))) }
        return out
    }

}

/// An app that can open the selected item.
struct OpenTarget: Identifiable {
    let app: URL
    var id: URL { app }
    var name: String { (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension }

    /// The default app first, then other likely ones. Code goes to an editor first.
    static func all(for item: ClipItem) -> [OpenTarget] {
        guard let url = url(for: item) else { return [] }
        let ws = NSWorkspace.shared
        var apps = [ws.urlForApplication(toOpen: url)].compactMap { $0 }
        if url.isFileURL {
            let kind = FileKind.of(url.path)
            if kind == .missing { return [] }
            func installed(_ ids: [String]) -> [URL] { ids.compactMap { ws.urlForApplication(withBundleIdentifier: $0) } }
            let editors = installed(["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed"])
            switch kind {
            // By content rather than by file type, which would offer video players for a .ts file.
            case .text: apps = editors + ws.urlsForApplications(toOpen: .sourceCode) + ws.urlsForApplications(toOpen: .plainText)
            case .folder: apps += editors + installed(["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal"])
            default: apps += ws.urlsForApplications(toOpen: url)
            }
        }
        var seen = Set<URL>()
        return apps.filter { seen.insert($0.standardizedFileURL).inserted }.prefix(3).map(OpenTarget.init)
    }

    static func url(for item: ClipItem) -> URL? {
        switch item.kind {
        case .file: item.filePaths.first.map { URL(fileURLWithPath: $0) }
        case .link: URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: nil
        }
    }

    func open(_ item: ClipItem) {
        let urls = item.kind == .file ? item.filePaths.map { URL(fileURLWithPath: $0) } : [Self.url(for: item)].compactMap { $0 }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil { DispatchQueue.main.async { NSSound.beep() } }
        }
    }
}
