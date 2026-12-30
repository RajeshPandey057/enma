import AppKit
import EnmaCore
import SwiftUI

@MainActor final class RingModel: ObservableObject {
    @Published var cards: [ClipItem] = []
    @Published var index = 0
    @Published var query: String?
    @Published var enlarged = false
    @Published var preview: Preview = .none
    @Published var marks = Marks()
    @Published var pane = RingMachine.Pane.list
    @Published var options: [RingAction] = []
    @Published var option = 0
    @Published var targets: [OpenTarget] = []
    /// Short message in the prompt line, gone after the next key.
    @Published var notice: String?
    @Published var facts: [Field] = []
    /// The name of the tool "." uses again.
    @Published var lastTool: String?
    /// How the paste can be fitted to the app in front, and whether the user asked for it.
    @Published var fit: String?
    @Published var fitted = false
    /// The kind of key or password found in the text, and whether it will be left out.
    @Published var secret: String?
    @Published var hidingKeys = false
    @Published var links = 0
    /// What D can read in the selected item, such as "jwt".
    @Published var readable: String?
    /// How many list items R would paste one by one.
    @Published var pieces = 0
    /// The compact wheel shown before the list.
    @Published var peek = false
    /// Usable screen size, and where the pointer was if the ring opens beside it.
    @Published var area = CGSize(width: 1440, height: 900)
    @Published var pointer: CGPoint?
    var frame: CGRect { RingLayout.frame(peek: peek, enlarged: wide, count: cards.count, area: area, pointer: pointer) }
    @Published var shown = false
    var onPick: (Int) -> Void = { _ in }
    var onOption: (Int) -> Void = { _ in }
    var onOpen: (OpenTarget) -> Void = { _ in }
    var selected: ClipItem? { cards.indices.contains(index) ? cards[index] : nil }
    var wide: Bool { enlarged || pane != .list }
}

/// The ring never becomes the active window, and macOS drops the first click on an inactive one unless told otherwise.
private final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class RingController {
    let model = RingModel()
    private var machine = RingMachine()
    /// Fixed while the ring is open, so a new copy or a pin cannot shift what is selected.
    private var session: [ClipItem] = []
    private let store: HistoryStore
    private let monitor: ClipboardMonitor
    private var builder: ActionBuilder
    private let paster: Paster
    private let queue: CursorQueue
    private let pad: Scratchpad
    private let tools: ToolPanels
    /// The items the choices above were made for. Moving to another item drops them.
    private var chosenFor: [UUID] = []
    private let prefs: Preferences
    private var panel: NSPanel?
    /// One window for each item, however often it is asked for.
    private var references: [UUID: NSPanel] = [:]
    private var clickMonitor: Any?
    private var pointerTimer: Timer?
    private var previewTask: Task<Void, Never>?
    private var previewedID: UUID?
    private var lastSpace = Date.distantPast

    /// Also called when a click closed it, which no key tells.
    var closed: () -> Void = {}
    var isOpen: Bool { machine.isOpen }
    var isSearching: Bool { machine.isSearching }
    /// Marked items if there are any, otherwise the selected one.
    private var subjects: [ClipItem] {
        let marked = model.marks.order.compactMap { id in session.first { $0.id == id } }
        return marked.isEmpty ? [model.selected].compactMap { $0 } : marked
    }

    init(store: HistoryStore, snippets: SnippetStore, monitor: ClipboardMonitor, paster: Paster, queue: CursorQueue, prefs: Preferences, pad: Scratchpad) {
        self.pad = pad
        self.store = store; self.monitor = monitor; self.paster = paster; self.queue = queue
        self.prefs = prefs
        tools = ToolPanels(store: store, paster: paster, prefs: prefs)
        builder = ActionBuilder(store: store, snippets: snippets, paster: paster, prefs: prefs)
        tools.say = { [pad] in pad.say($0) }
        model.onPick = { [weak self] i in
            guard let self else { return }
            if self.machine.pane != .list { self.send(.cancel) }
            self.machine.select(i, count: self.model.cards.count)
            self.model.marks = Marks()
            // Pasting uses the model's selection, so it has to catch up first.
            self.sync()
            self.send(.confirm)
        }
        model.onOption = { [weak self] i in
            guard let self else { return }
            while self.machine.option != i, self.machine.isOpen { self.send(.next) }
            self.send(.confirm)
        }
        model.onOpen = { [weak self] target in
            guard let self, let item = self.model.selected else { return }
            self.dismiss()
            target.open(item)
        }
    }

    /// Opened with ⌘V and nothing chosen yet. Letting go is then an ordinary paste of whatever is on the clipboard,
    /// which may be something Enma does not keep, such as a password from a password manager.
    private var ordinary = false
    func touched() {
        guard ordinary else { return }
        ordinary = false
        chosenFor = []
        updateFit()
    }

    func send(_ input: RingMachine.Input) {
        if ordinary, machine.isOpen, input == .modifierReleased {
            ordinary = false
            dismiss()
            Usage.shared.count(.paste)
            HotkeyTap.postPaste()
            return
        }
        if case .trigger = input {
            if !machine.isOpen { model.peek = Look.now.opening == .peek }
        } else if ![.next, .previous, .modifierReleased, .confirm].contains(input) { grow() }
        if !machine.isOpen {
            prefs.reloadIfChanged()
            ordinary = KeyCombo.open.isPaste
            monitor.poll()
            session = store.ringOrder
            model.cards = session
            paster.context.refresh { [weak self] in
                guard let self, self.machine.isOpen else { return }
                self.updateFit()
            }
        }
        if input == .togglePreview, machine.pane == .list {
            // The first tap acts at once. A quick second tap floats the preview instead of closing it.
            if machine.enlarged, Date().timeIntervalSince(lastSpace) < 0.35 { floatSelected() }
            lastSpace = Date()
        }
        model.notice = !machine.isOpen && monitor.access == .denied ? "macOS blocks the clipboard, see Settings" : nil
        let cards = model.cards, subjects = subjects, options = model.options
        let fitted = model.fitted, hidingKeys = model.hidingKeys
        switch machine.handle(input, count: cards.count, options: options.count) {
        case .none: break
        case .open: sync(); show()
        case .refresh: sync()
        case .close: hide()
        case .paste:
            Usage.shared.count(.paste)
            hide()
            // Also covers a key too far down a long text for the list to have shown it.
            let left = paster.paste(subjects, fitted: fitted, hidingKeys: hidingKeys)
            if let name = left.first { pad.say(left.count > 1 ? "\(left.count) keys left out" : "\(name) left out") }
        case .apply(let pane, let i):
            if pane == .tools { model.lastTool = options[i].title }
            hide(); apply(options[i], subjects)
        case .delete(let i):
            session.removeAll { $0.id == cards[i].id }
            model.marks.remove(cards[i].id)
            store.softDelete(cards[i].id)
            sync()
            model.notice = "deleted, z to undo"
        case .pin(let i):
            let pinned = !cards[i].pinned
            store.setPinned(cards[i].id, pinned)
            if let s = session.firstIndex(where: { $0.id == cards[i].id }) { session[s].pinned = pinned }
            sync()
        }
    }

    /// The wheel only shows items. Every other key needs the list, and nothing else opens it, so the wheel never changes while it is read.
    private func grow() { if model.peek { model.peek = false } }

    /// Holding V marks the current item, then keeps moving down and marking until it is released.
    func hold(first: Bool) -> Bool {
        guard machine.isOpen, machine.pane == .list, !machine.isSearching, let item = model.selected else { return false }
        touched()
        grow()
        if first {
            if model.marks.position(item.id) != nil { model.marks.remove(item.id); return false }
        } else {
            guard machine.index + 1 < model.cards.count else { return false }
            machine.select(machine.index + 1, count: model.cards.count)
            sync()
        }
        if let item = model.selected { model.marks.add(item.id) }
        updateFit()
        return true
    }

    func toggleMark() {
        guard machine.isOpen, machine.pane == .list, let item = model.selected else { return }
        model.marks.toggle(item.id)
        updateFit()
    }

    func undoDelete() {
        guard machine.isOpen, machine.pane == .list else { return }
        guard let item = store.undoDelete() else { model.notice = "nothing to undo"; return }
        session = store.ringOrder
        machine.select(session.firstIndex { $0.id == item.id } ?? 0, count: session.count)
        sync()
        model.notice = "restored"
    }

    func cycleFilter() {
        guard machine.isOpen, let query = machine.query else { return }
        send(.setQuery(Query.cyclingType(in: query)))
    }

    func openSelected() {
        guard machine.isOpen, let item = model.selected, let target = OpenTarget.all(for: item).first else { NSSound.beep(); return }
        model.onOpen(target)
    }

    private func dismiss() {
        if machine.pane != .list { send(.cancel) }
        send(.cancel)
    }

    private func sync() {
        let query = Query(machine.query ?? "")
        let cards = session.filter { query.matches($0) }
        machine.clamp(count: cards.count)
        let paneChanged = model.pane != machine.pane
        if paneChanged, let f = [.tools: .tools, .details: .details, .ai: .ai, .snippets: .snippets][machine.pane] as Usage.Feature? { Usage.shared.count(f) }
        if machine.query != nil, model.query == nil { Usage.shared.count(.search) }
        if machine.enlarged, !model.enlarged { Usage.shared.count(.preview) }
        model.cards = cards
        model.index = machine.index
        model.query = machine.query
        model.enlarged = machine.enlarged
        model.pane = machine.pane
        model.option = machine.option
        if paneChanged {
            builder.hidingKeys = model.hidingKeys
            switch machine.pane {
            case .list: model.options = []
            case .tools: model.options = builder.tools(subjects)
            case .details: model.options = builder.details(subjects)
            case .snippets: model.options = builder.snippetRows()
            case .ai: model.options = builder.aiRows(subjects)
            case .keys: model.options = KeyList.rows
            }
        }
        updateFit()
        loadPreview()
    }

    /// Works out what can be offered for the selected or marked items. Nothing here changes a paste by itself.
    private func updateFit() {
        guard machine.pane == .list, !machine.isSearching else { model.fit = nil; model.secret = nil; model.links = 0; model.readable = nil; model.pieces = 0; return }
        let items = subjects, ids = items.map(\.id), open = items.filter { !$0.sensitive && ![.image, .pdf, .file].contains($0.kind) }
        if ids != chosenFor { chosenFor = ids; model.fitted = prefs.smartPaste && !ordinary; model.hidingKeys = prefs.leaveOutKeys && !ordinary }
        model.fit = paster.note(for: items)
        model.secret = open.lazy.compactMap { Secrets.inside($0.text).first }.first
        model.readable = items.count == 1 && ![.image, .pdf, .file].contains(items[0].kind) ? Decode.read(items[0].text).map { "read the \($0.name)" } : nil
        model.pieces = 0
        if open.count == 1, items.count == 1, let p = Parts.split(open[0].text, code: open[0].kind == .code), p.steps.count > 1 {
            if model.readable == nil { model.readable = "split the \(p.kind)" }
            if p.kind == "list", open[0].text.count < 4000, oneByOne(items[0]).count == 1 { model.pieces = p.steps.count }
        }
        model.links = open.isEmpty ? 0 : Links.all(in: open.map(\.text).joined(separator: "\n")).count
    }

    func use(_ tool: RingTool) {
        guard machine.isOpen, machine.pane == .list, !machine.isSearching else { return }
        grow()
        model.notice = nil
        if let f = [.fit: .fit, .pipe: .command, .example: .example, .trail: .trail][tool] as Usage.Feature? { Usage.shared.count(f) }
        switch tool {
        case .fit:
            if model.fit == nil { model.notice = "nothing to fit here" } else { model.fitted.toggle() }
        case .keepKeys:
            // The row only looked at the start of the text.
            let found = subjects.contains { !$0.sensitive && ![.image, .pdf, .file].contains($0.kind) && !Secrets.inside(paster.text($0)).isEmpty }
            if found { model.hidingKeys.toggle() } else { model.notice = "no keys or passwords found" }
        case .again: chooseLastTool()
        case .pipe, .example, .trail:
            let items = subjects
            if let no = ToolPanels.refusal(tool, items, paster.text) { model.notice = no; return }
            dismiss()
            open(tool, items)
        }
    }
    private func open(_ tool: RingTool, _ items: [ClipItem]) {
        if tool != .trail, let no = ToolPanels.refusal(tool, items, paster.text) { pad.say(no); return }
        switch tool {
        case .pipe: tools.pipe(items)
        case .example: tools.example(items)
        case .trail: tools.trail()
        case .fit, .keepKeys, .again: break
        }
    }

    /// Opens the tools with the last one chosen, so its result is seen first and letting go pastes it.
    private func chooseLastTool() {
        guard let name = model.lastTool else { model.notice = "no tool used yet, x shows them"; return }
        builder.hidingKeys = model.hidingKeys
        guard let i = builder.tools(subjects).firstIndex(where: { $0.title == name }) else { model.notice = "\(name.lowercased()) does not fit this"; return }
        send(.tools)
        machine.choose(i)
        sync()
    }

    /// Every link in the selected or marked items, each in its own tab.
    func openLinks() {
        guard machine.isOpen, machine.pane == .list else { return }
        let found = Links.all(in: subjects.filter { !$0.sensitive }.map(paster.text).joined(separator: "\n"))
        guard !found.isEmpty else { model.notice = "no links in this"; return }
        dismiss()
        Task { if await LinkOpener.open(found) { pad.say(found.count > LinkOpener.most ? "opened the first \(LinkOpener.most) of \(found.count) links" : found.count == 1 ? "opened 1 link" : "opened \(found.count) links") } else { NSSound.beep() } }
    }

    func noteSubjects() {
        guard machine.isOpen, machine.pane == .list, !subjects.isEmpty else { return }
        // Oldest first, unless the user chose an order by marking.
        let items = subjects
        dismiss()
        Usage.shared.count(.note)
        pad.add(items, store: store)
    }

    private func loadPreview() {
        // Files are only touched once the preview is open.
        guard machine.enlarged, machine.pane == .list, let item = model.selected else {
            previewTask?.cancel()
            previewedID = nil
            model.preview = .none
            model.targets = []
            model.facts = []
            return
        }
        guard previewedID != item.id else { return }
        previewTask?.cancel()
        previewedID = item.id
        model.preview = .quick(item)
        model.targets = OpenTarget.all(for: item)
        previewTask = Task { [weak self] in
            // Fast tapping should not load every file on the way past.
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            self.model.facts = self.builder.facts(item)
            guard let full = await Preview.full(item, self.store) else { return }
            guard !Task.isCancelled, self.previewedID == item.id else { return }
            self.model.preview = full
        }
    }

    // MARK: Pasting

    private func apply(_ action: RingAction, _ items: [ClipItem]) {
        let target = NSWorkspace.shared.frontmostApplication?.processIdentifier, count = monitor.count
        if [Convert.Job.smaller.title, Convert.Job.gif.title].contains(action.title) { pad.say("working on it, this can take a while", for: 3) }
        Task {
            switch await action.run() {
            case .converted(let files, let s): paster.deliver([ClipReader.files(files.map(\.path))], to: target); pad.say(s, for: 2.5)
            // By now the user is doing something else, so nothing is typed into their app and a newer copy is left alone.
            case .ready(let file, let s):
                let free = monitor.count == count
                if free { monitor.offer(ClipReader.files([file.path])) }
                pad.say(s + (free ? ". ⌘V pastes it" : ". Saved beside the original"), for: 4)
            case .done: break
            case .failed: NSSound.beep()
            case .text(let s): paster.deliver([ClipReader.text(s)], to: target)
            case .payload(let p): paster.deliver([p], to: target)
            case .ask(let job, let input): tools.answer(job, input)
            case .askAndPaste(let job, let input):
                pad.say("\(job.title.lowercased())…")
                var answer = ""
                do { try await Assistant.run(job, on: input) { answer = $0 } } catch { pad.say(error.localizedDescription); return }
                if answer.isEmpty { pad.say("no answer") } else { paster.deliver([ClipReader.text(answer)], to: target) }
            case .parts(let p): paster.deliver(p, to: target)
            case .tool(let t): open(t, items)
            case .oneByOne(let parts, let item): Usage.shared.count(.queue); queue.start(parts, of: item)
            case .message(let s): pad.say(s)
            case .reveal(let s): pad.reveal(s)
            case .type(let s): if !(await Typist.type(s, into: target)) { pad.say("stopped, another app came to the front") }
            }
        }
    }

    /// Without marks: from the selected item up to the newest, in the order they were copied.
    private func oneByOne(_ selected: ClipItem) -> [ClipItem] {
        model.marks.order.isEmpty ? model.cards.filter { $0.createdAt >= selected.createdAt }.sorted { $0.createdAt < $1.createdAt } : subjects
    }

    /// Several items, or the pieces of one, each pasted where the user points.
    func queueSubjects() {
        guard machine.isOpen, machine.pane == .list, let selected = model.selected else { return }
        let items = oneByOne(selected), pieces = builder.pieces(items)
        dismiss()
        Usage.shared.count(.queue)
        if let pieces { queue.start(pieces, of: items[0]) } else { queue.start(items) }
    }

    // MARK: Windows

    private func floatSelected() {
        guard let item = model.selected, !item.sensitive else { return }
        references = references.filter { $1.isVisible }
        if let open = references[item.id] { open.orderFrontRegardless(); return }
        Task {
            let preview = await Preview.full(item, store) ?? .quick(item)
            guard references[item.id] == nil else { return }
            let p = floatingPanel(ReferenceView(item: item, preview: preview, files: { [store] in DragOut.files(of: item, store) }))
            references[item.id] = p
            p.orderFrontRegardless()
        }
    }

    private func floatingPanel(_ view: some View) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                        styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.appearance = Look.now.appearance
        p.level = Capture.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.sharingType = Capture.sharing
        p.minSize = NSSize(width: 260, height: 180)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        if let area = screenArea() {
            let step = CGFloat(references.count % 6) * 28
            p.setFrameTopLeftPoint(NSPoint(x: area.maxX - 500 - step, y: area.maxY - 20 - step))
        }
        // Dropping the view on close stops a playing video.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak p] _ in
            MainActor.assumeIsolated { p?.contentView = nil }
        }
        return p
    }

    /// Builds the window and fonts while the Mac is idle, so the first press is as quick as the rest.
    func warm() {
        guard panel == nil else { return }
        panel = makePanel()
        place()
        model.cards = Array(store.ringOrder.prefix(Look.now.rows))
        panel?.contentView?.layoutSubtreeIfNeeded()
        if let first = model.cards.first { _ = paster.note(for: [first]); _ = Secrets.inside(first.text); _ = Links.all(in: first.title) }
        model.cards = []
    }

    private func show() {
        let p = panel ?? makePanel()
        panel = p
        place()
        p.orderFrontRegardless()
        model.shown = true
        trackPointer()
        // The panel is not key, so it is not told when the pointer leaves the glass. Polling runs only while the ring is open.
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.trackPointer() } }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    /// The panel is larger than the glass. Clicks on its clear part must go to whatever is behind it.
    private func trackPointer() {
        guard let panel else { return }
        let f = model.frame
        let glass = NSRect(x: panel.frame.minX + f.minX, y: panel.frame.maxY - f.maxY, width: f.width, height: f.height)
        let outside = !glass.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != outside { panel.ignoresMouseEvents = outside }
    }

    private func hide() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        previewTask?.cancel()
        previewedID = nil
        panel?.orderOut(nil)
        model.shown = false
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        session = []
        model.cards = []
        model.preview = .none
        model.query = nil
        model.enlarged = false
        model.marks = Marks()
        model.pane = .list
        model.options = []
        model.targets = []
        model.notice = nil
        model.facts = []
        model.fit = nil
        model.fitted = false
        model.secret = nil
        model.hidingKeys = false
        model.links = 0
        chosenFor = []
        model.peek = false
        closed()
    }

    private func screenArea() -> NSRect? {
        (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
    }

    private func place() {
        guard let area = screenArea() else { return }
        model.area = area.size
        let m = NSEvent.mouseLocation
        model.pointer = Look.now.position == .pointer ? CGPoint(x: m.x - area.minX, y: area.maxY - m.y) : nil
        panel?.appearance = Look.now.appearance
        // The clear window covers the screen, so the glass can move and grow anywhere in it.
        panel?.setFrame(area, display: true)
    }

    private func makePanel() -> NSPanel {
        // Non-activating: the app being pasted into must keep keyboard focus.
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        // The window shadow would lag behind the glass as it changes size.
        p.hasShadow = false
        p.hidesOnDeactivate = false
        // Keeps clipboard contents out of screen sharing and recordings.
        p.sharingType = Capture.sharing
        let host = FirstClickView(rootView: RingStage(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}
