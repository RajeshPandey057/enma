import AppKit
import EnmaCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let scratch: URL?
    private let prefs: Preferences
    private let hotkeys = HotkeyTap()
    private var store: HistoryStore!
    private var snippets: SnippetStore!
    private var indexer: ImageIndexer!
    private var monitor: ClipboardMonitor!
    private var ring: RingController!
    private var pad: Scratchpad!
    private var status: NSStatusItem?
    private var statusMenu: NSMenu?
    private var screenshots: ScreenshotWatcher?
    private var settings: NSWindow?
    private let updater = Updater()
    private var warnedAboutWrites = false

    init(scratch: URL? = nil) {
        self.scratch = scratch
        prefs = Preferences(url: scratch?.appendingPathComponent("config") ?? Preferences.standardURL)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        guard scratch != nil || OneCopy.claim() else { NSApp.terminate(nil); return }
        do {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let dir = support.appendingPathComponent("Enma/History", isDirectory: true)
            let vault = try scratch == nil ? Vault.fromKeychain(service: "dev.rajeshpandey.enma", earlier: "dev.enma.app") : Vault(key: .init(size: .bits256))
            store = try HistoryStore(directory: scratch ?? dir, vault: vault)
            snippets = SnippetStore(file: SnippetFile(directory: scratch ?? dir, vault: vault))
        } catch {
            alert("Enma cannot open its history", "Your saved items were not changed. \(error)")
            NSApp.terminate(nil)
            return
        }
        store.onWriteError = { [weak self] error in
            guard let self, !self.warnedAboutWrites else { return }
            self.warnedAboutWrites = true
            self.alert("Enma could not save a copied item", error.localizedDescription)
        }
        store.prune(prefs.retention)
        monitor = ClipboardMonitor(store: store, prefs: prefs)
        let paster = Paster(store: store, monitor: monitor, prefs: prefs)
        if scratch != nil, ProcessInfo.processInfo.environment["ENMA_FILMED"] != nil { Capture.sharing = .readOnly }
        if scratch != nil { paster.testDestination = ProcessInfo.processInfo.environment["ENMA_DESTINATION"].flatMap(Destination.init(rawValue:)) }
        let queue = CursorQueue(paster: paster)
        hotkeys.isQueueActive = { queue.isActive }
        queue.changed = { [unowned self] in hotkeys.settle() }
        hotkeys.queueNext = { queue.next() }
        hotkeys.queueCancel = { queue.cancel() }
        hotkeys.queueSkip = { queue.skip() }
        hotkeys.queueBack = { queue.back() }
        hotkeys.queue = { [unowned self] in ring.queueSubjects() }
        pad = Scratchpad(prefs: prefs, paster: paster, folder: scratch ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Enma"))
        queue.say = { [unowned self] in pad.say($0) }
        paster.isPadFocused = { [unowned self] in pad.isFocused }
        monitor.isPadFocused = { [unowned self] in pad.isFocused }
        hotkeys.togglePad = { [unowned self] in Usage.shared.count(.pad); pad.toggle() }
        hotkeys.links = { [unowned self] in ring.openLinks() }
        hotkeys.tool = { [unowned self] in ring.use($0) }
        hotkeys.note = { [unowned self] in ring.noteSubjects() }
        TempFiles.clean(olderThan: scratch == nil ? 0 : 3600)
        ring = RingController(store: store, snippets: snippets, monitor: monitor, paster: paster, queue: queue, prefs: prefs, pad: pad)
        indexer = ImageIndexer(store: store, prefs: prefs, screenshots: scratch == nil && prefs.copyScreenshots ? ScreenshotWatcher.folder : nil)
        monitor.onCapture = { [unowned self] in indexer.run(); askEditor() }
        hotkeys.isOpen = { [unowned self] in ring.isOpen }
        ring.closed = { [unowned self] in hotkeys.settle() }
        hotkeys.pane = { [unowned self] in ring.model.pane }
        hotkeys.isSearching = { [unowned self] in ring.isSearching }
        hotkeys.send = { [unowned self] in ring.send($0) }
        hotkeys.touched = { [unowned self] in ring.touched() }
        hotkeys.hold = { [unowned self] in ring.hold(first: $0) }
        hotkeys.mark = { [unowned self] in ring.toggleMark() }
        hotkeys.undo = { [unowned self] in ring.undoDelete() }
        // Not inside the key press, because the question waits for an answer.
        hotkeys.clear = { [unowned self] in DispatchQueue.main.async { self.clear() } }
        hotkeys.cycleFilter = { [unowned self] in ring.cycleFilter() }
        hotkeys.open = { [unowned self] in ring.openSelected() }
        prefs.onChange = { [unowned self] in store.prune(prefs.retention); applyPreferences(); indexer.run() }
        applyPreferences()

        if scratch == nil { Usage.shared = Usage(key: Usage.builtInKey) }
        installMainMenu()
        monitor.start()
        indexer.run()
        if !hotkeys.start() || monitor.access == .denied { openSettings() }
        // Not inside this call, because a waiting window would hold up the rest of the launch.
        if Usage.shared.needsAnswer {
            RunLoop.main.perform { MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                Usage.shared.answer(Self.usageQuestion().runModal() == .alertFirstButtonReturn)
            } }
        }
        hotkeys.lost = { [unowned self] in waitForAccess() }
        if !hotkeys.isRunning { waitForAccess() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.ring.warm() }
        let tidy = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                TempFiles.clean(olderThan: 3600)
                Task { await Usage.shared.sendIfDue() }
                self?.keepUpToDate()
                guard let self, !self.ring.isOpen else { return }
                self.store.prune(self.prefs.retention)
            }
        }
        tidy.tolerance = 60
    }

    /// Picks up the permission as soon as it is granted, with no relaunch.
    private func waitForAccess() {
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
            MainActor.assumeIsolated { if let self, AXIsProcessTrusted(), self.hotkeys.start() { t.invalidate() } }
        }
    }

    /// The swap restarts Enma, so it waits until nothing is open or half done and nobody has touched the Mac for ten minutes.
    private func keepUpToDate() {
        guard scratch == nil, Updater.isPossible, prefs.autoUpdate else { return }
        Task { await updater.checkIfDue() }
        let away = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard case .ready = updater.state, away > 600, !ring.isOpen, !hotkeys.isQueueActive(), !pad.isShown, settings == nil, !prefs.paused else { return }
        installUpdate()
    }

    @objc private func installUpdate() {
        guard !CommandTools.shared.isBusy, Convert.shared.working == nil else { return }
        pad.save()
        store.flush()
        if updater.install() { updater.relaunch() } else { openSettings() }
    }

    /// With no menu bar icon, opening the app again is the way back to Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { openSettings(); return false }

    private func applyPreferences() {
        settings?.appearance = prefs.look.appearance
        hotkeys.padKey = KeyCombo(prefs.scratchpadKey)
        hotkeys.vimKeys = prefs.vimKeys
        hotkeys.shiftGoesBack = prefs.shiftGoesBack
        hotkeys.markDelay = Double(prefs.markDelay) / 1000
        hotkeys.keysChanged()
        KeyList.marking = prefs.markDelay > 0
        if prefs.showMenuIcon, status == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = Self.menuIcon
            let menu = NSMenu()
            menu.delegate = self
            statusMenu = menu
            item.button?.target = self
            item.button?.action = #selector(statusClicked)
            item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
            item.button?.appearsDisabled = prefs.paused
            status = item
        } else if !prefs.showMenuIcon, let item = status {
            NSStatusBar.system.removeStatusItem(item)
            status = nil
        }
        if prefs.copyScreenshots, scratch == nil, screenshots == nil { screenshots = ScreenshotWatcher() }
        if !prefs.copyScreenshots { screenshots = nil }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CommandTools.shared.isBusy else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Homebrew is still installing"
        a.informativeText = "Quitting now can leave the install unfinished."
        a.addButton(withTitle: "Keep Enma Open")
        a.addButton(withTitle: "Quit Anyway")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ note: Notification) { Convert.shared.stop(); pad?.save(); store?.flush() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, _ key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        add(hotkeys.isRunning ? "Hold \(KeyCombo.open.modifiers) and tap \(KeyCombo.open.name.uppercased()) to open" : "\(KeyCombo.open.label) needs Accessibility access", hotkeys.isRunning ? nil : #selector(openSettings))
        add("Scratchpad" + (KeyCombo(prefs.scratchpadKey).map { "  \($0.label)" } ?? ""), #selector(openPad))
        menu.addItem(.separator())
        if let w = Convert.shared.working { add("Stop “\(w)”", #selector(stopConverting)) }
        if case .ready(let v) = updater.state { add("Install Enma \(v) and Reopen", #selector(installUpdate)) }
        add(prefs.paused ? "Resume Capture  (⌥ click)" : "Pause Capture  (⌥ click)", #selector(togglePause))
        add("Clear History…", #selector(clear))
        add("Settings…", #selector(openSettings), ",")
        menu.addItem(.separator())
        if Contact.email != nil { add("Email Feedback…", #selector(emailFeedback)) }
        if Contact.issue != nil { add("Report on GitHub…", #selector(reportIssue)) }
        if Contact.email != nil || Contact.issue != nil { menu.addItem(.separator()) }
        add("Quit Enma", #selector(quit), "q")
    }

    /// Never visible, but ⌘C, ⌘V, ⌘Z and ⌘W in the Settings window only work through a main menu.
    private func installMainMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        let item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    @objc private func togglePause() {
        prefs.paused.toggle()
        status?.button?.appearsDisabled = prefs.paused
    }

    /// ⌥ and a click pauses at once. The icon is dim while nothing is saved.
    @objc private func statusClicked() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { togglePause(); return }
        guard let status else { return }
        // Set only for this click, or the menu would swallow the ⌥ click as well.
        status.menu = statusMenu
        status.button?.performClick(nil)
        status.menu = nil
    }

    @objc private func clear() {
        let a = NSAlert()
        a.messageText = "Clear clipboard history?"
        a.informativeText = "This cannot be undone. Pinned items are kept. The last copy is also removed from the Mac's clipboard."
        a.addButton(withTitle: "Clear History")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        store.clear(keepPinned: true)
        NSPasteboard.general.clearContents()
    }

    private func importMaccy() async -> String {
        // Reading and turning pictures into PNG can take a few seconds.
        let limit = prefs.maxItems, detect = prefs.detectSecrets, keep = prefs.keepPasswords
        let result = await Task.detached(priority: .userInitiated) {
            Result { try MaccyImport.read(limit: limit, detectSecrets: detect, keepPasswords: keep, passwordApps: Preferences.passwordApps) { id in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (FileManager.default.displayName(atPath: $0.path) as NSString).deletingPathExtension }
            } }
        }.value
        switch result {
        case .failure(let e): return e.localizedDescription
        case .success(let found):
            let r = store.merge(found, prefs.retention)
            indexer.run()
            return Self.importReport(new: r.new, kept: r.kept)
        }
    }

    static func importReport(new: Int, kept: Int) -> String {
        if new == 0 { return "Nothing new to import." }
        let left = new - kept, done = "Imported \(kept) \(kept == 1 ? "item" : "items")."
        return left == 0 ? done : done + " \(left) \(left == 1 ? "is" : "are") older than Enma keeps, or over its limit. To get \(left == 1 ? "it" : "them") too, raise Keep or Delete after, and import again."
    }

    @objc private func openSettings() {
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size), styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Enma Settings"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: SettingsView(
                prefs: prefs, snippets: snippets, updater: updater, installUpdate: { [weak self] in self?.installUpdate() }, clear: { [weak self] in self?.clear() }, importMaccy: { [weak self] in await self?.importMaccy() ?? "" }, quit: { NSApp.terminate(nil) }))
            // Otherwise the hidden title bar adds its height and leaves an empty strip below.
            host.safeAreaRegions = []
            w.contentView = host
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            w.center()
            w.appearance = prefs.look.appearance
            settings = w
            // Kept, the closed window would go on updating itself.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settings?.contentView = nil; self?.settings = nil }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    /// Neovim copies as plain text, so its file and language are asked for just after.
    private func askEditor() {
        guard let item = store.items.first, item.sourceBundleID == Themes.ghosttyID, !item.sensitive else { return }
        Task { [store] in
            guard let place = await Ghostty.front()?.vim?.place() else { return }
            store?.setOrigin(item.id, language: place.language, file: place.file, line: place.line)
        }
    }

    @objc private func stopConverting() { Convert.shared.stop() }
    @objc private func openPad() { pad.show() }
    @objc private func emailFeedback() { Contact.email.map { _ = NSWorkspace.shared.open($0) } }
    @objc private func reportIssue() { Contact.issue.map { _ = NSWorkspace.shared.open($0) } }
    @objc private func quit() { NSApp.terminate(nil) }

    static func usageQuestion() -> NSAlert {
        let a = NSAlert()
        a.messageText = "Share analytics?"
        a.informativeText = "Once a day Enma would send which features you used and roughly how often. It never sends what you copy, type or search.\n\nYou can change this in Settings, under privacy."
        // Neither button is the highlighted one, so the choice is a free one.
        a.addButton(withTitle: "Allow").keyEquivalent = ""
        a.addButton(withTitle: "No thanks").keyEquivalent = "\u{1b}"
        return a
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

private extension AppDelegate {
    /// The app icon's mark: four prompts that make a clover.
    static let menuIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let p = NSBezierPath()
            for quarter in 0..<4 {
                let arrow = NSBezierPath()
                arrow.move(to: NSPoint(x: -4.6, y: -7.2))
                arrow.curve(to: NSPoint(x: 0, y: -2.6), controlPoint1: NSPoint(x: -4.6, y: -7.2), controlPoint2: NSPoint(x: -1.2, y: -2.6))
                arrow.curve(to: NSPoint(x: 4.6, y: -7.2), controlPoint1: NSPoint(x: 1.2, y: -2.6), controlPoint2: NSPoint(x: 4.6, y: -7.2))
                var turn = AffineTransform(translationByX: 9, byY: 9)
                turn.rotate(byDegrees: CGFloat(quarter) * 90)
                arrow.transform(using: turn)
                p.append(arrow)
            }
            p.lineWidth = 1.5
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            NSColor.black.setStroke()
            p.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Enma"
        return image
    }()
}
