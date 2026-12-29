// Shows the main features one after another on a covered screen, slowly, for a video.
// Run it with scripts/showcase.sh. It uses a throwaway history, and your clipboard is put back afterwards.
// SCENES=name,name films only the named scenes, in film order. Unset films all of them.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.appearance = NSAppearance(named: .darkAqua)
func wait(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { if let e = app.nextEvent(matching: .any, until: min(end, Date().addingTimeInterval(0.01)), inMode: .default, dequeue: true) { app.sendEvent(e) } } }
/// Only the real keyboard and mouse count here, not the ones this script presses.
func quietFor() -> Double { [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min()! }

// MARK: The stage

final class Note: NSTextView {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // Asked of every view, also when a field has the cursor.
        guard e.modifierFlags.contains(.command), window?.firstResponder === self else { return super.performKeyEquivalent(with: e) }
        switch e.charactersIgnoringModifiers {
        case "v": pasteAsPlainText(nil); return true
        case "c": copy(nil); return true
        default: return super.performKeyEquivalent(with: e)
        }
    }
}
final class Field: NSTextField {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "v", let t = currentEditor() as? NSTextView { t.pasteAsPlainText(nil); return true }
        return super.performKeyEquivalent(with: e)
    }
}
final class Stage: NSWindow { override var canBecomeKey: Bool { true }; override var canBecomeMain: Bool { true } }
final class Backdrop: NSView {
    override func draw(_ r: NSRect) {
        NSGradient(starting: NSColor(red: 0.13, green: 0.12, blue: 0.20, alpha: 1), ending: NSColor(red: 0.05, green: 0.06, blue: 0.10, alpha: 1))!.draw(in: bounds, angle: -60)
    }
}
final class Caps: NSView {
    var keys: [String] = [] { didSet { needsDisplay = true } }
    override func draw(_ r: NSRect) {
        let font = NSFont.systemFont(ofSize: 26, weight: .semibold)
        var x: CGFloat = 0
        for k in keys {
            let t = NSAttributedString(string: k, attributes: [.font: font, .foregroundColor: NSColor.white]), w = max(56, t.size().width + 34)
            let box = NSBezierPath(roundedRect: NSRect(x: x + 1, y: 1, width: w - 2, height: 54), xRadius: 13, yRadius: 13)
            NSColor.white.withAlphaComponent(0.13).setFill(); box.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke(); box.lineWidth = 1.5; box.stroke()
            t.draw(at: NSPoint(x: x + (w - t.size().width) / 2, y: 28 - t.size().height / 2))
            x += w + 10
        }
    }
}

/// Only the built-in display is filmed. It is found by its ID, because the external display may be the main one.
func displayID(_ s: NSScreen) -> CGDirectDisplayID? { (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
guard let builtin = NSScreen.screens.first(where: { displayID($0).map { CGDisplayIsBuiltin($0) != 0 } ?? false }), let builtinID = displayID(builtin) else { print("No built-in display to film on"); exit(7) }
let screen = builtin.frame
/// The built-in display in global coordinates, with the origin at the top left of the main display.
let cg = CGDisplayBounds(builtinID)
/// Where the pointer was before the take, put back at the end.
var pointerStart: CGPoint?
let window = Stage(contentRect: screen, styleMask: .borderless, backing: .buffered, defer: false)
let stage = Backdrop(frame: NSRect(origin: .zero, size: screen.size))
window.contentView = stage
window.setFrame(screen, display: true)
// Above floating videos and notes, and below Enma. Scenes with floating Enma windows lower it to .normal.
let backdropLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
window.level = backdropLevel
func label(_ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat, _ frame: NSRect, _ align: NSTextAlignment = .center) -> NSTextField {
    let l = NSTextField(labelWithString: ""); l.font = .systemFont(ofSize: size, weight: weight); l.textColor = NSColor.white.withAlphaComponent(alpha)
    l.alignment = align; l.frame = frame; stage.addSubview(l); return l
}
let W = screen.width, H = screen.height
let caption = label(42, .bold, 1, NSRect(x: 40, y: H - 142, width: W - 80, height: 56))
let noteFrame = NSRect(x: W * 0.14, y: H - 385, width: W * 0.46, height: 222)
let paper = NSView(frame: noteFrame)
paper.wantsLayer = true; paper.layer!.backgroundColor = NSColor(white: 0.98, alpha: 1).cgColor; paper.layer!.cornerRadius = 18
stage.addSubview(paper)
let note = Note(frame: paper.bounds.insetBy(dx: 26, dy: 16))
note.appearance = NSAppearance(named: .aqua)
note.isRichText = false; note.drawsBackground = false; note.textColor = .black; note.insertionPointColor = .systemBlue
note.font = .systemFont(ofSize: 25); note.isAutomaticQuoteSubstitutionEnabled = false; note.isAutomaticDashSubstitutionEnabled = false; note.isAutomaticSpellingCorrectionEnabled = false; note.isContinuousSpellCheckingEnabled = false
let style = NSMutableParagraphStyle(); style.lineSpacing = 6; note.defaultParagraphStyle = style; note.typingAttributes = [.font: note.font!, .foregroundColor: NSColor.black, .paragraphStyle: style]
paper.addSubview(note)
let caps = Caps(frame: NSRect(x: noteFrame.maxX + 36, y: noteFrame.midY - 28, width: W - noteFrame.maxX - 40, height: 56)); stage.addSubview(caps)
let title = label(84, .bold, 1, NSRect(x: 0, y: H / 2 - 95, width: W, height: 104)), subtitle = label(30, .regular, 0.75, NSRect(x: 0, y: H / 2 - 150, width: W, height: 42))
let icon = NSImageView(frame: NSRect(x: W / 2 - 80, y: H / 2 + 30, width: 160, height: 160)); icon.image = NSImage(contentsOfFile: CommandLine.arguments[2]); icon.imageScaling = .scaleProportionallyUpOrDown; stage.addSubview(icon)

/// A picture drawn in code, so the film needs no personal file.
func png(_ size: NSSize, _ draw: @escaping (NSRect) -> Void) -> Data {
    let image = NSImage(size: size, flipped: false) { r in draw(r); return true }
    return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
}
let sunPNG = png(NSSize(width: 560, height: 360)) { r in
    NSColor(red: 0.98, green: 0.92, blue: 0.78, alpha: 1).setFill(); r.fill()
    NSColor(red: 0.96, green: 0.56, blue: 0.20, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: 360, y: 200, width: 130, height: 130)).fill()
    NSColor(red: 0.16, green: 0.42, blue: 0.60, alpha: 1).setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 560, height: 120)).fill()
}
let wordsPNG = png(NSSize(width: 680, height: 200)) { r in
    NSColor.white.setFill(); r.fill()
    ("Lighthouse invoice" as NSString).draw(at: NSPoint(x: 28, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 60), .foregroundColor: NSColor.black])
}

// MARK: Keys and the pointer

let pb = NSPasteboard.general
let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { i in Dictionary(uniqueKeysWithValues: i.types.compactMap { t in i.data(forType: t).map { (t, $0) } }) }
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-showcase-\(UUID())")
var enma = Process()
var optionDown = false, movie: Process?
/// When the recording started. Scene start times are counted from here.
var recordStart = Date()
/// The destination the running Enma was started with. Only the Tab scene needs another one.
var destination: String?
let V: CGKeyCode = 9, X: CGKeyCode = 7, D: CGKeyCode = 2, R: CGKeyCode = 15, S: CGKeyCode = 1, F: CGKeyCode = 3, space: CGKeyCode = 49
let N: CGKeyCode = 45, E: CGKeyCode = 14, T: CGKeyCode = 17, A: CGKeyCode = 0, Z: CGKeyCode = 6, U: CGKeyCode = 32, P: CGKeyCode = 35
let esc: CGKeyCode = 53, tab: CGKeyCode = 48, delete: CGKeyCode = 51, ret: CGKeyCode = 36, down: CGKeyCode = 125, up: CGKeyCode = 126, question: CGKeyCode = 44, pipe: CGKeyCode = 42, dot: CGKeyCode = 47
/// Key codes for the letters, digits and marks that scenes type into lists and forms.
let letterCodes: [Character: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, ",": 43, ".": 47, " ": 49]
/// Scenes in film order. The script stops at a name it does not know.
let sceneNames = ["paste", "older", "back", "hold", "search", "preview", "float", "case", "again", "sum", "json", "phone", "unix", "contact", "list", "tab", "token", "keep", "password", "snippet", "example", "pipe", "image", "webp", "ai", "pad", "trail", "pin", "delete", "keys", "end"]
let wanted: Set<String>? = ProcessInfo.processInfo.environment["SCENES"].map { Set($0.split(separator: ",").map { String($0) }) }
func on(_ name: String) -> Bool { wanted?.contains(name) ?? true }

func finish(_ code: Int32, _ why: String = "") -> Never {
    if let p = pointerStart { CGWarpMouseCursorPosition(p) }
    if optionDown { post(58, false, []) }
    if let m = movie, m.isRunning { m.interrupt(); m.waitUntilExit() }
    if enma.isRunning { enma.terminate(); enma.waitUntilExit() }
    pb.clearContents()
    pb.writeObjects(saved.map { d in let i = NSPasteboardItem(); d.forEach { i.setData($1, forType: $0) }; return i })
    try? FileManager.default.removeItem(at: dir)
    if !why.isEmpty { print(why) }
    exit(code)
}
func post(_ c: CGKeyCode, _ down: Bool, _ f: CGEventFlags) { let e = CGEvent(keyboardEventSource: nil, virtualKey: c, keyDown: down)!; e.flags = f; e.post(tap: .cgSessionEventTap) }
/// Keys go to whatever is in front. Enma's own windows may take the front too, so they count as ours.
func guardFront() {
    guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == getpid() || front.processIdentifier == enma.processIdentifier else { finish(3, "STOPPED: another app came to the front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown")") }
}
func option(_ d: Bool) { guardFront(); optionDown = d; post(58, d, d ? .maskAlternate : []); caps.keys = d ? ["⌥ option"] : []; wait(d ? 0.45 : 0.3) }
/// The modifier names for the key caps.
func modNames(_ f: CGEventFlags) -> [String] {
    [(CGEventFlags.maskControl, "⌃ control"), (.maskAlternate, "⌥ option"), (.maskShift, "⇧ shift"), (.maskCommand, "⌘ command")].filter { f.contains($0.0) }.map(\.1)
}
/// One key press. `extra` adds modifiers, such as shift, to the ones already held.
func press(_ c: CGKeyCode, _ name: String, _ extra: CGEventFlags = [], hold: Double = 0.07, then: Double = 0.9) {
    guardFront()
    let f = (optionDown ? CGEventFlags.maskAlternate : []).union(extra)
    caps.keys = modNames(f) + [name]
    post(c, true, f); wait(hold); post(c, false, f); wait(then)
    caps.keys = modNames(optionDown ? .maskAlternate : [])
}
/// Types plain text key by key, so the keys are seen, not only the text. Capitals use shift.
func typeKeys(_ s: String) {
    for c in s {
        guard let code = letterCodes[Character(c.lowercased())] else { continue }
        press(code, String(c), c.isUppercase ? [.maskShift] : [], hold: 0.05, then: 0.1)
    }
}
/// Runs `body` with ⌥ held, and pastes by letting go.
func ring(_ body: () -> Void) { rest(); option(true); body(); option(false); wait(1.3) }
/// Presses ⌥S, which skips one part of a queue.
func skip() { optionDown = true; post(58, true, .maskAlternate); press(S, "S", then: 0.9); post(58, false, []); optionDown = false; caps.keys = [] }

/// Moves the pointer along a curve. `target` is in global coordinates, top left of the main display.
func moveCG(to target: CGPoint, _ time: Double = 0.6) {
    let from = CGEvent(source: nil)!.location, n = max(1, Int(time * 60))
    for i in 1...n {
        let t = Double(i) / Double(n), e = t * t * (3 - 2 * t)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: from.x + (target.x - from.x) * e, y: from.y + (target.y - from.y) * e), mouseButton: .left)!.post(tap: .cgSessionEventTap); wait(1 / 60)
    }
}
/// `p` is a point in the stage, which is the built-in display, with the origin at its bottom left.
func move(to p: NSPoint, _ time: Double = 0.6) { moveCG(to: CGPoint(x: cg.minX + p.x, y: cg.minY + H - p.y), time) }
/// Where the list opens: under the note, not over it.
func rest() { move(to: NSPoint(x: noteFrame.minX - 10, y: noteFrame.minY - 6), 0.45) }
func doubleClick() {
    guardFront()
    let at = CGEvent(source: nil)!.location
    caps.keys = ["double-click"]
    for (i, n) in [1, 1, 2, 2].enumerated() { let e = CGEvent(mouseEventSource: nil, mouseType: i % 2 == 0 ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)!; e.setIntegerValueField(.mouseEventClickState, value: Int64(n)); e.post(tap: .cgSessionEventTap); wait(0.04) }
    wait(1.3); caps.keys = []
}
func click() {
    guardFront()
    let at = CGEvent(source: nil)!.location
    for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cgSessionEventTap); wait(0.08) }
}

func type(_ s: String) { for c in s { note.insertText(String(c), replacementRange: note.selectedRange()); wait(0.035) } }
func newLine() { note.setSelectedRange(NSRange(location: note.string.utf16.count, length: 0)); note.insertText("\n", replacementRange: note.selectedRange()) }
/// Selects text in the note where it can be seen, and copies it with ⌘C.
func copy(_ s: String, quick: Bool = false) {
    note.setSelectedRange((note.string as NSString).range(of: s, options: .backwards)); wait(quick ? 0.35 : 0.7)
    guardFront()
    caps.keys = ["⌘ command", "C"]
    post(8, true, .maskCommand); wait(0.06); post(8, false, .maskCommand); wait(quick ? 0.6 : 1)
    caps.keys = []
    note.setSelectedRange(NSRange(location: note.string.utf16.count, length: 0))
}
var results: [String] = []
func expect(_ name: String, _ ok: Bool) { results.append((ok ? "ok    " : "FAIL  ") + name); print(results.last!) ; if !ok { print("      note:", note.string.debugDescription) } }

// MARK: Forms and floating windows

/// A form under the note, with one text field for each name.
func form(_ names: [String]) -> (view: NSView, fields: [Field]) {
    let view = NSView(frame: NSRect(x: noteFrame.minX, y: noteFrame.minY - 290, width: noteFrame.width, height: 262))
    view.wantsLayer = true; view.layer!.backgroundColor = paper.layer!.backgroundColor; view.layer!.cornerRadius = 18
    var fields: [Field] = []
    for (i, name) in names.enumerated() {
        // Four fields fit when they are closer together.
        let y = (names.count > 3 ? 200 : 182) - CGFloat(i) * (names.count > 3 ? 54 : 72)
        let l = NSTextField(labelWithString: name); l.font = .systemFont(ofSize: 21, weight: .medium); l.textColor = .darkGray; l.frame = NSRect(x: 30, y: y + 5, width: 104, height: 30)
        let f = Field(frame: NSRect(x: 140, y: y, width: noteFrame.width - 170, height: 42)); f.font = .systemFont(ofSize: 23); f.appearance = NSAppearance(named: .aqua); f.bezelStyle = .roundedBezel
        view.addSubview(l); view.addSubview(f); fields.append(f)
    }
    stage.addSubview(view)
    return (view, fields)
}
func place(_ f: Field, in view: NSView) -> NSPoint { NSPoint(x: view.frame.minX + f.frame.midX + 60, y: view.frame.minY + f.frame.midY) }
/// Moves to a field and double-clicks it, which pastes the next part of the queue there.
func fill(_ f: Field, _ view: NSView, _ time: Double = 0.5) { move(to: place(f, in: view), time); wait(0.5); doubleClick() }
/// Every Enma window is checked after each scene. One centred outside the built-in display stops the take. Menu bar items are left out.
func checkOnBuiltin() {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where w[kCGWindowOwnerPID as String] as? Int32 == enma.processIdentifier {
        guard (w[kCGWindowLayer as String] as? Int ?? 0) < 24, let b = CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary), !b.isEmpty else { continue }
        if !cg.contains(CGPoint(x: b.midX, y: b.midY)) { finish(8, "Enma opened outside the built-in display: layer \(w[kCGWindowLayer as String] ?? "?") bounds \(b)") }
    }
}
/// Frames of the Enma windows for tools and previews, in screen points from the top. Read only with the list closed, which shares this level.
func enmaFloating() -> [CGRect] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { $0[kCGWindowOwnerPID as String] as? Int32 == enma.processIdentifier && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
        .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }
}
/// Moves the window Enma just opened under the note, so nothing is covered. False if none opened.
@discardableResult func settle() -> Bool {
    var list: CFTypeRef?
    for _ in 0..<40 {
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(enma.processIdentifier), kAXWindowsAttribute as CFString, &list)
        if let w = (list as? [AXUIElement])?.first {
            var at = CGPoint(x: cg.minX + noteFrame.minX, y: cg.minY + H - noteFrame.minY + 18)
            return AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &at)!) == .success
        }
        wait(0.02)
    }
    return false
}
/// Starts Enma with a throwaway history. `dest` sets the destination a test paste goes to.
func startEnma(_ dest: String?) {
    enma = Process()
    enma.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]); enma.arguments = ["--store", dir.path]
    var env = ProcessInfo.processInfo.environment.merging(["ENMA_FILMED": "1"]) { $1 }
    env["ENMA_DESTINATION"] = dest
    enma.environment = env
    try! enma.run(); destination = dest; wait(2)
    window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); wait(0.5); guardFront()
}
/// Restarts Enma only when it must run with another destination. Its window is not on screen then.
func enmaAs(_ dest: String?) {
    guard dest != destination else { return }
    enma.terminate(); enma.waitUntilExit()
    startEnma(dest)
}

/// One scene. Its caption shows while it runs, and it is skipped when SCENES leaves it out.
func scene(_ name: String, _ text: String, _ body: () -> Void) {
    guard on(name) else { return }
    print("scene \(name) starts at \(String(format: "%.1f", Date().timeIntervalSince(recordStart)))s")
    note.string = ""; caps.keys = []
    title.isHidden = true; subtitle.isHidden = true; icon.isHidden = true
    paper.isHidden = false; caption.stringValue = text
    window.makeFirstResponder(note)
    wait(1.3); enmaAs(name == "tab" ? "terminal" : nil)
    body(); wait(1.5); checkOnBuiltin()
}
func card(_ big: String, _ small: String, _ time: Double) {
    paper.isHidden = true; caption.stringValue = ""; caps.keys = []
    title.stringValue = big; subtitle.stringValue = small; title.isHidden = false; subtitle.isHidden = false; icon.isHidden = false
    wait(time)
}

// MARK: Start

if let wanted, let bad = wanted.first(where: { !sceneNames.contains($0) }) { print("Unknown scene: \(bad). Scenes: \(sceneNames.joined(separator: ","))"); exit(6) }

let quiet = Double(ProcessInfo.processInfo.environment["QUIET"] ?? "8")!
for _ in 0..<1500 where quietFor() < quiet { wait(1) }
guard quietFor() >= quiet else { print("SKIPPED: keyboard in use"); exit(2) }
app.finishLaunching()
card("Enma", "A clipboard manager for Mac", 0)
window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
try! "open-as = list\nsmart-paste = false\nposition = pointer\ntheme = dark\nbackground-opacity = 0.95\nfont-size = 14\nrows = 8\napp-icons = false\ntouch-id = false\n".write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
// The pointer goes to the built-in display before Enma starts, so its list opens there.
pointerStart = CGEvent(source: nil)!.location
CGWarpMouseCursorPosition(CGPoint(x: cg.minX + W - 40, y: cg.minY + H - 40))
startEnma(nil)
// Text recognition is slow the first time a build uses it. Warm it up before filming.
if on("image") { pb.clearContents(); pb.setData(wordsPNG, forType: .png); wait(Double(ProcessInfo.processInfo.environment["OCR_WAIT"] ?? "75")!) }
let recorder = Process()
// screencapture numbers the displays in the order CoreGraphics lists them, from 1.
var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
CGGetActiveDisplayList(16, &ids, &count)
let displayNumber = (ids.prefix(Int(count)).firstIndex(of: builtinID) ?? 0) + 1
recorder.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); recorder.arguments = ["-v", "-x", "-D\(displayNumber)", CommandLine.arguments[3]]
// It stops at a key typed into its input, so it gets a silent one.
recorder.standardInput = Pipe()
try! recorder.run(); movie = recorder; recordStart = Date()
wait(2)
guard recorder.isRunning else { finish(4, "The recording did not start") }

card("Enma", "A clipboard manager for Mac", 2.5)

scene("paste", "Copy as usual. Press ⌥V to paste.") {
    type("Lunch on Friday at 1 pm"); copy("Lunch on Friday at 1 pm"); newLine()
    ring { press(V, "V", then: 1.6) }
    expect("paste", note.string == "Lunch on Friday at 1 pm\nLunch on Friday at 1 pm")
}
scene("older", "Everything you copied is still there.") {
    type("Blue bicycle\nGreen teapot\nRed umbrella")
    for s in ["Blue bicycle", "Green teapot", "Red umbrella"] { copy(s, quick: true) }
    newLine()
    ring { press(V, "V", then: 1.2); press(V, "V", then: 0.9); press(V, "V", then: 1.3) }
    expect("older copy", note.string.hasSuffix("umbrella\nBlue bicycle"))
}
scene("back", "Press ⇧V to move back up the list.") {
    for s in ["Coffee beans, dark roast", "Pencils, HB", "Printer paper, A4"] { type(s); copy(s); newLine() }
    ring { press(V, "V", then: 0.9); press(V, "V", then: 0.9); press(V, "V", then: 0.9); press(V, "V", [.maskShift], then: 1.4) }
    expect("back up", note.string.hasSuffix("Printer paper, A4\nPencils, HB"))
}
scene("hold", "Hold V to paste several together.") {
    ring { press(V, "hold V", hold: 0.35 + 0.22 * 2 + 0.1, then: 1.5) }
    expect("several", note.string == "Printer paper, A4\nPencils, HB\nCoffee beans, dark roast")
}
scene("search", "Press F to search.") {
    for s in ["Quarterly report draft", "Oat milk, two cartons"] { type(s); copy(s); newLine() }
    rest(); option(true); press(V, "V", then: 0.9); press(F, "F", then: 0.8); option(false)
    typeKeys("quarter"); press(ret, "return", then: 1.5)
    expect("search", note.string.hasSuffix("Oat milk, two cartons\nQuarterly report draft"))
}
scene("preview", "Press space to preview a copy.") {
    let long = "Team notes. The release moves to Friday. Maya checks the build and Sam writes the release note. We ship after the 3 pm review, and the rollback plan stays ready for one full day."
    note.insertText(long, replacementRange: note.selectedRange()); wait(0.4)
    copy(long)
    rest(); option(true); press(V, "V", then: 0.9); press(space, "space", then: 2.2); press(esc, "esc", then: 0.3); option(false)
    pb.clearContents(); pb.setData(sunPNG, forType: .png); wait(1.0)
    rest(); option(true); press(V, "V", then: 0.9); press(space, "space", then: 2.2); press(esc, "esc", then: 0.3); option(false)
    expect("previews paste nothing", note.string == long)
}
scene("float", "Press space twice to float a preview.") {
    type("Dentist, Tuesday 9:30"); copy("Dentist, Tuesday 9:30"); newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(space, "space", then: 0.12); press(space, "space", then: 0); settle(); wait(0.5); press(esc, "esc", then: 0.4); option(false)
    wait(1.8)
    let floated = enmaFloating().count == 1
    expect("floats", floated)
    // The close button is in the top left corner of the window.
    if let f = enmaFloating().first { moveCG(to: CGPoint(x: f.minX + 13, y: f.minY + 13), 0.6); wait(0.3); click() }
    wait(0.8)
    expect("float closed", floated && enmaFloating().isEmpty && note.string == "Dentist, Tuesday 9:30\n")
}
scene("case", "Press X to change it before you paste.") {
    type("notes from the monday meeting"); copy("notes from the monday meeting"); newLine()
    ring { press(V, "V", then: 1); press(X, "X", then: 1.4); for _ in 0..<3 { press(X, "X", then: 0.7) }; wait(0.7) }
    expect("title case", note.string.hasSuffix("\nNotes From The Monday Meeting"))
}
scene("again", "Press . to use the last tool on another copy.") {
    // Uses the Title Case tool chosen in the case scene, so run the two together.
    type("pick up the parcel"); copy("pick up the parcel"); newLine()
    ring { press(V, "V", then: 1); press(dot, ".", then: 1.4) }
    expect("last tool again", note.string.hasSuffix("\nPick Up The Parcel"))
}
scene("sum", "It adds up numbers, too.") {
    type("12.50\n8.25\n19.99"); copy("12.50\n8.25\n19.99"); newLine(); type("Total: ")
    ring { press(V, "V", then: 1); press(X, "X", then: 2) }
    expect("sum", note.string.hasSuffix("Total: 40.74"))
}
scene("json", "Press X to tidy up JSON.") {
    // Rows for this copy: Paste as plain text, Paste part by part, Format JSON.
    type(#"{"city":"Berlin","country":"Germany"}"#); copy(#"{"city":"Berlin","country":"Germany"}"#); newLine()
    ring { press(V, "V", then: 1); press(X, "X", then: 0.8); press(X, "X", then: 0.8); press(X, "X", then: 0.8); wait(0.6) }
    expect("format json", note.string.contains("\n  \"city\": \"Berlin\""))
}
scene("phone", "Press D to look inside a copy.") {
    type("+1 (415) 555-0132"); copy("+1 (415) 555-0132"); newLine()
    ring { press(V, "V", then: 1); press(D, "D", then: 1.8); press(D, "D", then: 1.6) }
    expect("phone", note.string.hasSuffix("\n4155550132"))
}
scene("unix", "Press D on a Unix time to read the date.") {
    type("1766900000"); copy("1766900000"); newLine()
    ring { press(V, "V", then: 0.9); press(D, "D", then: 0.9); press(D, "D", then: 0.9); press(D, "D", then: 1.6) }
    expect("unix time", note.string.hasSuffix("\n2025-12-28T05:33:20Z"))
}
scene("contact", "Paste a contact part by part.") {
    type("Jane Doe\nAcme Ltd\njane@example.com"); copy("Jane Doe\nAcme Ltd\njane@example.com"); newLine()
    // The parts are first name, last name, company and email.
    let (view, fields) = form(["First name", "Last name", "Company", "Email"])
    move(to: NSPoint(x: noteFrame.maxX + 20, y: noteFrame.minY - 6), 0.45); option(true); press(V, "V", then: 1.0); press(X, "X", then: 0.6); press(X, "X", then: 0.9); option(false); wait(0.8)
    move(to: place(fields[0], in: view), 0.9); wait(0.6); doubleClick()
    for f in fields.dropFirst() { fill(f, view) }
    wait(1)
    expect("contact form", fields.map(\.stringValue) == ["Jane", "Doe", "Acme Ltd", "jane@example.com"])
    view.removeFromSuperview()
}
scene("list", "Press R to paste a list, one item at a time.") {
    type("- `Maya Chen`\n- **Acme Ltd**\n- maya@example.com\n- Berlin")
    copy("- `Maya Chen`\n- **Acme Ltd**\n- maya@example.com\n- Berlin")
    let (view, fields) = form(["Name", "Email", "City"])
    wait(1)
    move(to: NSPoint(x: noteFrame.maxX + 20, y: noteFrame.minY - 6), 0.45); option(true); press(V, "V", then: 1.4); press(R, "R", then: 0.3); option(false); wait(0.8)
    move(to: place(fields[0], in: view), 0.9); wait(0.6); doubleClick()
    // The form has no field for the company.
    caption.stringValue = "⌥S skips one you do not need."; wait(1.2)
    skip()
    fill(fields[1], view); fill(fields[2], view)
    window.makeFirstResponder(nil); wait(1)
    expect("form", fields.map(\.stringValue) == ["Maya Chen", "maya@example.com", "Berlin"])
    if fields.map(\.stringValue) != ["Maya Chen", "maya@example.com", "Berlin"] { print(fields.map(\.stringValue)) }
    view.removeFromSuperview()
}
scene("tab", "Tab fits a paste to a terminal.") {
    type("$ echo hi\n"); copy("$ echo hi\n")
    ring { press(V, "V", then: 1.0); press(tab, "tab", then: 1.2) }
    expect("tab fits", note.string.hasSuffix("$ echo hi\necho hi"))
}
scene("token", "Keys and tokens are left out when you paste.") {
    let token = "ghp_" + String(repeating: "x1", count: 18)
    type("Deploy with \(token)"); copy("Deploy with \(token)"); newLine()
    ring { press(V, "V", then: 2.4) }
    expect("token", note.string.hasSuffix("[GitHub token removed]"))
}
scene("keep", "Press U to keep a key that would be left out.") {
    let token = "ghp_" + String(repeating: "x1", count: 18)
    type("Deploy with \(token)"); copy("Deploy with \(token)"); newLine()
    ring { press(V, "V", then: 1.2); press(U, "U", then: 1.6) }
    expect("keep token", note.string.hasSuffix("\nDeploy with \(token)"))
}
scene("password", "A password shows as dots in the list.") {
    // A made-up value, marked as a password the way password managers mark it.
    pb.clearContents(); pb.setString("fake-demo-42", forType: .string); pb.setString("", forType: .init("org.nspasteboard.ConcealedType")); wait(1.0)
    ring { press(V, "V", then: 2.2) }
    expect("password", note.string == "fake-demo-42")
}
scene("snippet", "Save a copy with X, then paste it with S.") {
    type("Thanks, talk soon"); copy("Thanks, talk soon"); newLine()
    // The last rows are the services macOS offers, and saving comes just before them.
    let after = ["com.apple.Notes.SharingExtension", "com.apple.reminders.sharingextension"].filter { NSSharingService(named: .init($0)) != nil }.count
    rest(); option(true); press(V, "V", then: 0.9); press(X, "X", then: 0.6)
    for _ in 0...after { press(up, "↑", then: 0.35) }
    option(false); wait(1)
    type("Hi Maya,"); newLine()
    ring { press(V, "V", then: 0.9); press(S, "S", then: 1.4) }
    expect("snippet", note.string.hasSuffix("Hi Maya,\nThanks, talk soon"))
}
scene("example", "Press E to teach a change by example.") {
    type("Oat milk\nWhole milk\nSkim milk"); copy("Oat milk\nWhole milk\nSkim milk"); newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(E, "E", then: 0); expect("example window", settle()); wait(0.3); option(false); wait(1.0)
    press(0, "a", [.maskCommand], then: 0.5)
    typeKeys("- Oat milk"); wait(1.0)
    press(ret, "return", [.maskCommand], then: 1.5)
    expect("example", note.string.hasSuffix("- Oat milk\n- Whole milk\n- Skim milk"))
}
scene("pipe", "Press | to run a command on a copy.") {
    type("pear"); copy("pear"); newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(pipe, "|", then: 0); expect("command window", settle()); wait(0.3); option(false); wait(0.6)
    typeKeys("rev"); press(ret, "return", then: 2.2)
    press(ret, "return", then: 1.2)
    expect("pipe", note.string.hasSuffix("\nraep"))
}
scene("image", "Press X to read the words in a picture.") {
    pb.clearContents(); pb.setData(wordsPNG, forType: .png); wait(1.0)
    rest(); option(true); press(V, "V", then: 0.9); press(X, "X", then: 1.2); option(false); wait(1.0)
    expect("text in image", note.string.trimmingCharacters(in: .whitespacesAndNewlines) == "Lighthouse invoice")
}
scene("webp", "Pictures can be converted to WebP.") {
    pb.clearContents(); pb.setData(sunPNG, forType: .png); wait(1.0)
    rest(); option(true); press(V, "V", then: 0.9); press(X, "X", then: 0.6)
    for _ in 0..<6 { press(down, "↓", then: 0.35) }
    wait(1.8); press(esc, "esc", then: 0.3); option(false)
    expect("webp row shown, nothing pasted", note.string == "")
}
scene("ai", "Press A to see the prompts for a copy.") {
    type("Meeting moved to 3 pm"); copy("Meeting moved to 3 pm"); newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(A, "A", then: 2.5); press(esc, "esc", then: 0.5); press(esc, "esc", then: 0.3); option(false)
    expect("ai list, nothing run", note.string == "Meeting moved to 3 pm\n")
}
scene("pad", "N adds a copy to the scratchpad. ⌃⌥N opens it.") {
    type("Wi-Fi guest: Lumiere"); copy("Wi-Fi guest: Lumiere"); newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(N, "N", then: 1.2); option(false); wait(0.6)
    expect("added, nothing pasted", note.string == "Wi-Fi guest: Lumiere\n")
    expect("in the scratchpad file", (try? String(contentsOf: dir.appendingPathComponent("Scratchpad.md"), encoding: .utf8)) == "Wi-Fi guest: Lumiere\n")
    press(N, "N", [.maskControl, .maskAlternate], then: 0); expect("scratchpad window", settle()); wait(2.5)
    press(N, "N", [.maskControl, .maskAlternate], then: 1.0)
}
scene("trail", "T shows a work trail of what you copied.") {
    rest(); option(true); press(V, "V", then: 0.9); press(T, "T", then: 0); expect("trail window", settle()); wait(0.3); option(false); wait(2.5)
    press(esc, "esc", then: 0.4)
    expect("trail closed", enmaFloating().isEmpty)
}
scene("pin", "Press P to pin a copy.") {
    for s in ["Office Wi-Fi, guest", "Lunch order, 2 pm", "Parking, level 3"] { type(s); copy(s); newLine() }
    // A pinned copy comes right after the newest one.
    rest(); option(true); press(V, "V", then: 0.9); press(V, "V", then: 0.9); press(V, "V", then: 0.9); press(P, "P", then: 1.4); press(esc, "esc", then: 0.5); option(false); wait(0.6)
    rest(); option(true); press(V, "V", then: 0.9); press(V, "V", then: 1.0); option(false); wait(0.8)
    expect("pinned copy second", note.string.hasSuffix("\nOffice Wi-Fi, guest"))
    // Unpin, so the next scenes start from the same list.
    rest(); option(true); press(V, "V", then: 0.9); press(V, "V", then: 0.9); press(P, "P", then: 1.0); press(esc, "esc", then: 0.5); option(false)
}
scene("delete", "Delete removes a copy. Z brings it back.") {
    for s in ["Old receipt", "Shopping list"] { type(s); copy(s); newLine() }
    rest(); option(true); press(V, "V", then: 0.9); press(delete, "delete", then: 1.2); option(false); wait(0.8)
    expect("deleted, next copy pasted", note.string.hasSuffix("Shopping list\nOld receipt"))
    newLine()
    rest(); option(true); press(V, "V", then: 0.9); press(Z, "Z", then: 1.2); option(false); wait(0.8)
    expect("undo brings it back", note.string.hasSuffix("Old receipt\nShopping list"))
}
scene("keys", "Press ? to see every key.") {
    rest(); option(true); press(V, "V", then: 0.9); press(question, "?", then: 3.0); press(esc, "esc", then: 0.5); press(esc, "esc", then: 0.3); option(false)
    expect("keys shown, nothing pasted", note.string == "")
}
if on("end") { card("Enma", "Free and open source", 3.5) }
finish(results.contains { $0.hasPrefix("FAIL") } ? 1 : 0, "Recorded")
