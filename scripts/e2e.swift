// Real key presses against a running Enma, pasted into this script's own window.
// Usage: swift scripts/e2e.swift <path to Enma binary>. Your clipboard is put back afterwards.
import AppKit
import Carbon

final class Pad: NSTextView {
    var dropped: URL?
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.fileURL] }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { dropped = NSURL(from: s.draggingPasteboard) as URL?; return dropped != nil }
    override func concludeDragOperation(_ s: NSDraggingInfo?) {}
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "v" { pasteAsPlainText(nil); return true }
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "a" { selectAll(nil); return true }
        return super.performKeyEquivalent(with: e)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
let pad = Pad(frame: window.contentView!.bounds)
window.title = "Enma test"; window.contentView!.addSubview(pad); window.center()
// Low enough that the short ring does not cover it.
window.setFrameOrigin(NSPoint(x: window.frame.minX, y: NSScreen.main!.visibleFrame.midY - 200))
func wait(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { if let e = app.nextEvent(matching: .any, until: min(end, Date().addingTimeInterval(0.01)), inMode: .default, dequeue: true) { app.sendEvent(e) } } }
func typing() -> Double { [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min()! }

app.finishLaunching()
// The user may be working. Wait for a quiet keyboard and mouse before taking them over.
let quiet = Double(ProcessInfo.processInfo.environment["QUIET"] ?? "20")!
for _ in 0..<1500 where typing() < quiet { wait(1) }
guard typing() >= quiet else { print("SKIPPED: keyboard in use"); exit(2) }

let pb = NSPasteboard.general
let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { i in Dictionary(uniqueKeysWithValues: i.types.compactMap { t in i.data(forType: t).map { (t, $0) } }) }
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-e2e-\(UUID())")
var enma = Process()
enma.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]); enma.arguments = ["--store", dir.path]
let config = dir.appendingPathComponent("config")
/// The checks start from plain settings and turn on what they test.
func plainSettings() {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try! "smart-paste = false\nopen-as = list\ntouch-id = false\n".write(to: config, atomically: true, encoding: .utf8)
}
plainSettings()
try! enma.run()
/// Edits the settings file the way a text editor would, then waits for the app to notice.
func setting(_ line: String) { try! ((try! String(contentsOf: config, encoding: .utf8)) + line + "\n").write(to: config, atomically: true, encoding: .utf8); wait(1.8) }
/// Restarts with a different app standing in for the one in front.
func restart(as destination: String?) {
    enma.terminate(); enma.waitUntilExit()
    enma = Process(); enma.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    try? FileManager.default.removeItem(at: dir); plainSettings()
    enma.arguments = ["--store", dir.path]
    if let destination { enma.environment = ProcessInfo.processInfo.environment.merging(["ENMA_DESTINATION": destination]) { $1 } }
    try! enma.run(); wait(2)
}
/// The page is typed in Latin letters. The command window has to manage that by itself, so the user's keyboard is back for it.
let keyboard = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
func latin(_ on: Bool) { TISSelectInputSource(on ? TISCopyCurrentASCIICapableKeyboardInputSource().takeRetainedValue() : keyboard); wait(0.3) }
func finish(_ code: Int32) -> Never {
    latin(false)
    key(58, false, [])
    enma.terminate(); enma.waitUntilExit()
    pb.clearContents()
    pb.writeObjects(saved.map { d in let i = NSPasteboardItem(); d.forEach { i.setData($1, forType: $0) }; return i })
    try? FileManager.default.removeItem(at: dir)
    exit(code)
}
func key(_ c: CGKeyCode, _ down: Bool, _ f: CGEventFlags) { let e = CGEvent(keyboardEventSource: nil, virtualKey: c, keyDown: down)!; e.flags = f; e.post(tap: .cgSessionEventTap) }
func tap(_ c: CGKeyCode, hold: Double = 0.05) { key(c, true, .maskAlternate); wait(hold); key(c, false, .maskAlternate); wait(0.12) }
func plain(_ c: CGKeyCode) { key(c, true, []); wait(0.04); key(c, false, []); wait(0.1) }
func opt(_ d: Bool) { key(58, d, d ? .maskAlternate : []); wait(0.05) }
func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); wait(0.45) }
var failed = 0
func say(_ ok: Bool, _ name: String) { if !ok { failed += 1 }; print(ok ? "ok    " : "FAIL  ", name) }
func check(_ name: String, _ want: String, settle: Double = 0.6, _ body: () -> Void) {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else { print("STOPPED: another app came to the front"); finish(3) }
    pad.string = ""; body(); wait(settle)
    let ok = pad.string == want
    if !ok { failed += 1 }
    print(ok ? "ok    " : "FAIL  ", name, ok ? "" : "got \(pad.string.debugDescription), wanted \(want.debugDescription)")
}
window.makeKeyAndOrderFront(nil); window.makeFirstResponder(pad); app.activate(ignoringOtherApps: true); wait(2)

let V: CGKeyCode = 9, X: CGKeyCode = 7, D: CGKeyCode = 2, esc: CGKeyCode = 53
copy("alpha"); copy("beta"); copy("gamma")
check("quick press pastes the newest", "gamma") { opt(true); tap(V); opt(false) }
check("second press moves down one", "beta") { opt(true); tap(V); tap(V); opt(false) }
check("escape pastes nothing", "") { opt(true); tap(V); tap(esc); opt(false) }
check("holding V marks several", "gamma\nbeta\nalpha") { opt(true); tap(V, hold: 0.35 + 0.22 * 2 + 0.1); opt(false) }
check("X changes case", "GAMMA") { opt(true); tap(V); tap(X); tap(X); opt(false) }
check(". uses that tool again", "BETA") { opt(true); tap(V); tap(V); tap(47); opt(false) }
check("a click beside the glass reaches the app and closes the ring", "") {
    let old = CGEvent(source: nil)!.location, f = window.frame
    let at = CGPoint(x: f.midX, y: NSScreen.screens[0].frame.maxY - f.minY - 60)
    opt(true); tap(V); wait(0.4)
    CGWarpMouseCursorPosition(at); wait(0.15)
    for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cgSessionEventTap); wait(0.05) }
    CGWarpMouseCursorPosition(old); wait(0.1); opt(false)
}
check("a click on a row pastes that row", "alpha") {
    let old = CGEvent(source: nil)!.location, area = NSScreen.main!.visibleFrame
    let top = NSScreen.screens[0].frame.maxY - (area.midY + 446 / 2)
    let at = CGPoint(x: area.midX, y: top + 38 + 75)
    opt(true); tap(V); wait(0.4)
    CGWarpMouseCursorPosition(at); wait(0.15)
    for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cgSessionEventTap); wait(0.05) }
    CGWarpMouseCursorPosition(old); wait(0.1); opt(false)
}
copy("10"); copy("20.5"); copy("30")
check("X adds marked numbers", "60.5") { opt(true); tap(V, hold: 0.89); tap(X); opt(false) }
check("X again multiplies", "6150") { opt(true); tap(V, hold: 0.89); tap(X); tap(X); opt(false) }
check("D gives the total", "60.5") { opt(true); tap(V, hold: 0.89); tap(D); opt(false) }
check("V goes from details back to the list, on the next item", "20.5") { opt(true); tap(V); tap(D); tap(D); tap(V); opt(false) }
copy("one"); copy("two")
check("delete then paste skips it", "one") { opt(true); tap(V); tap(51); opt(false) }
check("undo brings it back", "two") { opt(true); tap(V); tap(6); opt(false) }
check("search by word", "beta") { opt(true); tap(V); tap(3); opt(false); for c: CGKeyCode in [11, 14, 17] { plain(c) }; plain(36) }
copy("https://example.com/page")
copy("three")
check("tab filters by type", "https://example.com/page") { opt(true); tap(V); tap(3); opt(false); plain(48); plain(48); plain(36) }
check("saving a snippet pastes nothing", "") { opt(true); tap(V); tap(X)
    // The last rows are the services macOS offers, and saving comes just before them.
    let after = ["com.apple.Notes.SharingExtension", "com.apple.reminders.sharingextension"].filter { NSSharingService(named: .init($0)) != nil }.count
    for _ in 0...after { tap(126) }
    opt(false) }
copy("four")
check("a snippet pastes", "three") { opt(true); tap(V); tap(1); opt(false) }
copy("maplesyrup"); pb.clearContents(); wait(2)
check("a copy cleared by its app is kept", "maplesyrup") { opt(true); tap(V); opt(false) }
let picture = NSImage(size: NSSize(width: 600, height: 160), flipped: false) { r in
    NSColor.white.setFill(); r.fill()
    ("Lighthouse invoice" as NSString).draw(at: NSPoint(x: 30, y: 50), withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]); return true
}
pb.clearContents(); pb.setData(NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!, forType: .png)
// macOS can take a minute to prepare text recognition the first time a new build uses it.
wait(Double(ProcessInfo.processInfo.environment["OCR_WAIT"] ?? "75")!)
copy("five")
// The picture cannot paste into a plain text view, so look at what reached the clipboard.
check("search opens on a word inside a picture", "") { opt(true); tap(V); tap(3); opt(false); for c: CGKeyCode in [37, 34, 5, 4, 17] { plain(c) }; plain(36) }
let foundPicture = pb.data(forType: .png) != nil
if !foundPicture { failed += 1 }
print(foundPicture ? "ok    " : "FAIL  ", "and picks that picture")
let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("enma e2e.txt")
try! Data("x".utf8).write(to: file)
pb.clearContents(); pb.writeObjects([file as NSURL]); wait(0.45)
check("a file gives its path to a plain text view", file.standardizedFileURL.path, settle: 1.2) { opt(true); tap(V); opt(false) }
let back = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first?.path == file.standardizedFileURL.path
if !back { failed += 1 }
print(back ? "ok    " : "FAIL  ", "the file is back on the clipboard for ⌘V")
func floating() -> Int {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter {
        $0[kCGWindowOwnerPID as String] as? Int32 == enma.processIdentifier && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow))
    }.count
}
check("floating a preview pastes nothing", "") { opt(true); tap(V); tap(49); tap(49); wait(0.4); tap(esc); opt(false) }
if floating() != 1 { failed += 1 }
print(floating() == 1 ? "ok    " : "FAIL  ", "the floating panel stays open")
check("floating it again pastes nothing", "") { opt(true); tap(V); tap(49); tap(49); wait(0.4); tap(esc); opt(false) }
say(floating() == 1, "and it is still one panel")
check("another item floats too", "") { opt(true); tap(V); tap(V); tap(49); tap(49); wait(0.4); tap(esc); opt(false) }
say(floating() == 2, "in a panel of its own")
func doubleClick() {
    let at = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.minY - 60)
    CGWarpMouseCursorPosition(at); wait(0.1)
    for n in [1, 1, 2, 2].enumerated() { let e = CGEvent(mouseEventSource: nil, mouseType: n.offset % 2 == 0 ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)!; e.setIntegerValueField(.mouseEventClickState, value: Int64(n.element)); e.post(tap: .cgSessionEventTap); wait(0.03) }
    wait(0.8)
}
let home = CGEvent(source: nil)!.location
pb.clearContents(); pb.setData(NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!, forType: .png); wait(0.6)
func panels() -> [CGRect] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter {
        $0[kCGWindowOwnerPID as String] as? Int32 == enma.processIdentifier && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow))
    }.compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }
}
check("floating a picture pastes nothing", "") { opt(true); tap(V); tap(49); tap(49); wait(0.6); tap(esc); opt(false) }
if let f = panels().first {
    let from = CGPoint(x: f.minX + 100, y: f.minY + 60), to = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.minY - 60)
    func mouse(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cgSessionEventTap); wait(0.03) }
    mouse(.mouseMoved, from); mouse(.leftMouseDown, from)
    for i in 1...20 { mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * CGFloat(i) / 20, y: from.y + (to.y - from.y) * CGFloat(i) / 20)) }
    wait(0.3); mouse(.leftMouseUp, to); wait(0.8)
}
say(pad.dropped?.pathExtension == "png" && (pad.dropped.flatMap { try? Data(contentsOf: $0) }?.count ?? 0) > 100, "the picture can be dragged out as a file")
restart(as: nil)
copy("name"); copy("mail"); copy("phone")
check("R pastes one item per double-click, oldest first", "name") { opt(true); tap(V); tap(V); tap(V); tap(15); opt(false); wait(0.2); doubleClick() }
check("and the next with ⌥V", "mail") { opt(true); tap(V); opt(false) }
check("escape stops the queue", "phone") { plain(esc); wait(0.1); opt(true); tap(V); opt(false) }
copy("Jane Doe\nAcme Ltd\njane@example.com")
// "Paste part by part" is the second row under X.
check("X pastes a contact part by part", "Jane") { opt(true); tap(V); tap(X); tap(X); opt(false); wait(0.3); doubleClick() }
check("⌥S skips a part", "Acme Ltd") { opt(true); tap(1); tap(V); opt(false) }
check("⌥Z goes back a part", "Acme Ltd") { opt(true); tap(6); tap(V); opt(false) }
check("the last part ends it", "jane@example.com") { opt(true); tap(V); opt(false) }
wait(1); say(pb.string(forType: .string) == "Jane Doe\nAcme Ltd\njane@example.com", "and the whole contact is back on the clipboard")
check("D starts with the first part", "Jane") { opt(true); tap(V); tap(D); opt(false) }
copy("- `one`\n- **two**\n- three")
check("R pastes a list item by item, without its marks", "one") { opt(true); tap(V); tap(15); opt(false); wait(0.3); doubleClick() }
check("⌥S skips an item", "three") { opt(true); tap(1); tap(V); opt(false) }
wait(1)
copy("name"); copy("mail"); copy("phone")
CGWarpMouseCursorPosition(home)
setting("open-as = peek")
check("the wheel pastes on a quick tap", "mail") { opt(true); tap(V); tap(V); opt(false) }
check("the wheel waits as long as it is held", "name") { opt(true); tap(V); wait(1.2); tap(V); tap(V); opt(false) }
check("a tool opens the list from the wheel", "PHONE") { opt(true); tap(V); tap(X); tap(X); opt(false) }
setting("position = pointer")
check("opening at the pointer", "mail") { opt(true); tap(V); tap(V); opt(false) }
restart(as: "terminal")
copy("$ echo hi\n")
check("letting go pastes the exact copy", "$ echo hi\n") { opt(true); tap(V); opt(false) }
check("tab fits it to the terminal", "echo hi") { opt(true); tap(V); tap(48); opt(false) }
wait(0.6); say(pb.string(forType: .string) == "$ echo hi\n", "the original is back on the clipboard")
check("X still pastes it as copied", "$ echo hi\n") { opt(true); tap(V); tap(X); opt(false) }
check("tab twice goes back to the copy", "$ echo hi\n") { opt(true); tap(V); tap(48); tap(48); opt(false) }
copy("$ echo two\n")
check("moving on drops the choice", "$ echo hi\n") { opt(true); tap(V); tap(48); tap(V); opt(false) }
pb.clearContents(); pb.writeObjects([file as NSURL]); wait(0.45)
check("D on a file starts with its path", file.standardizedFileURL.path, settle: 1.2) { opt(true); tap(V); tap(2); opt(false) }
setting("files-as-path = true")
check("the path can be the default", file.standardizedFileURL.path, settle: 1.2) { opt(true); tap(V); opt(false) }
opt(true); tap(V); tap(2); opt(false); wait(0.5)
say(pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]), "and D then offers the file")
wait(1); copy("$ echo hi\n"); copy("$ echo two\n")
setting("smart-paste = true")
check("always fitting can be turned on", "echo two") { opt(true); tap(V); opt(false) }
restart(as: "chat")
let marked = "# Plan\n\nShip **today**\n\n- one\n- two"
copy(marked)
var html = "", plainText = ""
opt(true); tap(V); tap(48); opt(false)
for _ in 0..<60 { wait(0.01); if let h = pb.string(forType: .html) { html = h; plainText = pb.string(forType: .string) ?? "" } }
say(html.contains("<b>today</b>") && html.contains("<ul><li>one</li>") && plainText == marked, "chat: Markdown arrives formatted, with plain text beside it")
wait(1)
opt(true); tap(V); tap(0); opt(false); wait(1)
say(floating() == 1, "A opens an answer panel")
restart(as: nil)
copy("kept"); copy("note this")
let padFile = dir.appendingPathComponent("Scratchpad.md")
check("N adds to the scratchpad and pastes nothing", "") { opt(true); tap(V); tap(45); opt(false) }
say((try? String(contentsOf: padFile, encoding: .utf8)) == "note this\n", "the item is in the file")
setting("scratchpad-key = option+n")
latin(true)
check("the scratchpad takes the keyboard, and escape gives it back", "") { opt(true); tap(45); opt(false); wait(0.5); plain(7); plain(esc); wait(0.4) }
say((try? String(contentsOf: padFile, encoding: .utf8)) == "note this\nx", "typing went into the page")
check("⌘↩ pastes the page", "note this\nx", settle: 1.2) { opt(true); tap(45); opt(false); wait(0.5); key(36, true, .maskCommand); key(36, false, .maskCommand) }
setting("scratchpad-vim = true")
// g g d w, i, z, esc, then ":q" and return.
check("Vim edits the page, and :q gives the keyboard back", "", settle: 1) { opt(true); tap(45); opt(false); wait(0.5)
    for c: CGKeyCode in [5, 5, 2, 13, 34, 6, 53] { plain(c) }
    key(41, true, .maskShift); key(41, false, .maskShift); wait(0.1); plain(12); plain(36) }
say((try? String(contentsOf: padFile, encoding: .utf8)) == "zthis\nx", "and the edits are in the file")
latin(false)
check("W with no link does nothing", "") { opt(true); tap(V); tap(13); tap(esc); opt(false) }
let token = "ghp_" + String(repeating: "a1", count: 18)
copy("use \(token) now")
check("a key inside text is left out", "use [GitHub token removed] now") { opt(true); tap(V); opt(false) }
wait(0.6); say(pb.string(forType: .string) == "use \(token) now", "⌘V still has the full copy")
check("U keeps the key", "use \(token) now") { opt(true); tap(V); tap(32); opt(false) }
copy(token)
check("a key copied by itself pastes", token) { opt(true); tap(V); opt(false) }
check("? shows the keys and pastes nothing", "") { opt(true); tap(V); tap(44); opt(false) }
copy("SGVsbG8gd29ybGQh")
check("D reads Base64", "Hello world!") { opt(true); tap(V); tap(2); opt(false) }
copy("Ab1$xyzQ")
check("a masked item can be typed key by key", "Ab1$xyzQ", settle: 1.2) { opt(true); tap(V); tap(X); tap(X); opt(false) }
copy("pear")
check("a command runs on return and pastes on the next", "raep", settle: 1.2) { opt(true); tap(V); tap(42); opt(false); wait(0.6); for c: CGKeyCode in [15, 14, 9] { plain(c) }; plain(36); wait(3); plain(36) }
check("escape closes the command window with nothing pasted", "") { opt(true); tap(V); tap(42); opt(false); wait(0.6); plain(7); plain(esc); wait(0.3) }
copy("a1\nb2")
check("a typed command runs on return", "a1\nb2", settle: 1.2) { opt(true); tap(V); tap(42); opt(false); wait(0.6); for c: CGKeyCode in [1, 31, 15, 17] { plain(c) }; plain(36); wait(3); plain(36) }
setting("vim-keys = true")
check("J moves down and K up", "pear") { opt(true); tap(V); tap(38); tap(38); tap(40); opt(false) }
check("E opens the example window, and escape closes it", "") { opt(true); tap(V); tap(14); opt(false); wait(0.5); plain(esc); wait(0.3) }
check("T opens the trail, and escape closes it", "") { opt(true); tap(V); tap(17); opt(false); wait(0.5); plain(esc); wait(0.3) }
// The same list, opened with other keys. ⌘V has the most to get wrong, because every app already uses it.
restart(as: nil)
for (name, mod, down, code) in [("option+v", CGKeyCode(58), CGEventFlags.maskAlternate, V), ("control+v", 59, .maskControl, V), ("control+b", 59, .maskControl, 11), ("command+b", 55, .maskCommand, 11), ("command+v", 55, .maskCommand, V)] {
    setting("open-key = \(name)")
    func hold(_ d: Bool) { key(mod, d, d ? down : []); wait(0.05) }
    func press(_ c: CGKeyCode, _ t: Double = 0.05) { key(c, true, down); wait(t); key(c, false, down); wait(0.12) }
    copy("alpha"); copy("beta"); copy("gamma")
    check("\(name): a quick press pastes the newest", "gamma") { hold(true); press(code); hold(false) }
    check("\(name): a second press moves down", "beta") { hold(true); press(code); press(code); hold(false) }
    check("\(name): a third, slowly", "alpha") { hold(true); press(code); wait(0.6); press(code); press(code); hold(false) }
    check("\(name): escape pastes nothing", "") { hold(true); press(code); press(code); press(esc); hold(false) }
    check("\(name): X changes case", "BETA") { hold(true); press(code); press(code); press(X); press(X); hold(false) }
    check("\(name): D and back", "beta") { hold(true); press(code); wait(0.4); press(D); press(code); hold(false) }
    check("\(name): delete, then undo", "gamma") { hold(true); press(code); wait(0.4); press(51); press(6); hold(false) }
    check("\(name): holding marks several", "gamma\nbeta\nalpha", settle: 1) { hold(true); press(code, (name == "command+v" ? 0.25 : 0) + 0.35 + 0.22 * 2 + 0.1); hold(false) }
    check("\(name): search", "alpha") { hold(true); press(code); wait(0.4); press(3); hold(false); for c: CGKeyCode in [0, 37, 35] { plain(c) }; plain(36) }
    check("\(name): space and tab stay in the list", "gamma", settle: 1) { hold(true); press(code); wait(0.4); press(49); press(49); press(48); press(48); hold(false) }
    say(NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(), "\(name): and no other app came up")
}
let secret = "use \(token) now"
copy(secret)
check("⌘V alone pastes everything, keys too", secret) { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.05); key(V, false, .maskCommand); key(55, false, []) }
check("also when ⌘ is held for long", secret) { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.05); key(V, false, .maskCommand); wait(1); key(55, false, []) }
// What a password manager does: marked as a password, then cleared.
func password(_ s: String, _ mark: String = "ConcealedType") { pb.clearContents(); pb.setString(s, forType: .string); pb.setString("", forType: .init("org.nspasteboard." + mark)); wait(0.6) }
setting("open-key = option+v")
password("hunter2"); copy("newer")
check("a password is kept and pastes", "hunter2") { opt(true); tap(V); tap(V); opt(false) }
say(pb.types?.contains(.init("org.nspasteboard.ConcealedType")) == true, "and other apps still see that it is a password")
check("D and letting go pastes it", "hunter2") { opt(true); tap(V); tap(V); tap(D); opt(false) }
check("D twice shows it and pastes nothing", "", settle: 1) { opt(true); tap(V); tap(V); tap(D); tap(D); opt(false) }
password("letmein9"); pb.clearContents(); wait(2)
check("it stays after its app clears the clipboard", "letmein9") { opt(true); tap(V); opt(false) }
setting("open-key = command+v")
// Marked as passing, so Enma does not keep it.
password("hunter3", "TransientType")
check("⌘V pastes something that Enma does not keep", "hunter3") { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.05); key(V, false, .maskCommand); key(55, false, []) }
check("also when ⌘ is held for long, not the copy before it", "hunter3") { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.05); key(V, false, .maskCommand); wait(1); key(55, false, []) }
copy("fast")
check("five quick ⌘V paste five times", "fastfastfastfastfast") { for _ in 0..<5 { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.03); key(V, false, .maskCommand); key(55, false, []); wait(0.06) } }
check("⌘A straight after ⌘V selects what was pasted, so typing replaces it", "x") { key(55, true, .maskCommand); key(V, true, .maskCommand); wait(0.03); key(V, false, .maskCommand); key(0, true, .maskCommand); wait(0.03); key(0, false, .maskCommand); key(55, false, []); wait(0.2); latin(true); plain(7); latin(false) }
let size = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }) ?? 0
print("history size on disk:", size, "bytes"); try? FileManager.default.removeItem(at: file)
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
finish(failed == 0 ? 0 : 1)
