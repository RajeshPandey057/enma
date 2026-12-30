import AppKit
import EnmaCore

/// Things the user asks for with a key of their own while the ring is open.
enum RingTool { case fit, keepKeys, pipe, example, trail, again }

extension KeyCombo {
    /// What opens the list. Set by Preferences, and read by everything that names the key.
    @MainActor static var open = KeyCombo("option+v")!
    /// The key every app already pastes with, so it must keep doing that.
    var isPaste: Bool { command && !option && !control && !shift && code == 9 }
    /// Added to delete it clears the whole history. ⌘, unless ⌘ is already held to keep the list open.
    var clearing: (flag: CGEventFlags, symbol: String) { command ? (.maskAlternate, "⌥") : (.maskCommand, "⌘") }
    /// The modifiers that are held while the list is open. Letting go of any of them pastes.
    var held: CGEventFlags { [option ? .maskAlternate : [], command ? .maskCommand : [], control ? .maskControl : []] }
    /// Shift is let through with ⌥, as it always was. With the others it belongs to the app, such as ⇧⌘V.
    func matches(_ code: Int64, _ flags: CGEventFlags) -> Bool {
        code == self.code && flags.intersection([.maskAlternate, .maskCommand, .maskControl]) == held
            && (flags.contains(.maskShift) == shift || held == .maskAlternate)
    }
}

/// Global keyboard listener. It swallows keys only for the opening key and while the ring is open.
@MainActor final class HotkeyTap {
    var isOpen: () -> Bool = { false }
    var isSearching: () -> Bool = { false }
    var send: (RingMachine.Input) -> Void = { _ in }
    /// Called while V stays down. The argument is true the first time. Return false to stop.
    var hold: (Bool) -> Bool = { _ in false }
    var mark: () -> Void = {}
    var open: () -> Void = {}
    var undo: () -> Void = {}
    var clear: () -> Void = {}
    var queue: () -> Void = {}
    var note: () -> Void = {}
    var links: () -> Void = {}
    var tool: (RingTool) -> Void = { _ in }
    var togglePad: () -> Void = {}
    var padKey: KeyCombo?
    var vimKeys = false
    var shiftGoesBack = true
    /// Seconds the opening key is held before it marks. Zero turns marking off, also for M.
    var markDelay = 0.18
    var pane: () -> RingMachine.Pane = { .list }
    var isQueueActive: () -> Bool = { false }
    var queueNext: () -> Void = {}
    var queueCancel: () -> Void = {}
    var queueSkip: () -> Void = {}
    var queueBack: () -> Void = {}
    private var queueArmed = false
    var cycleFilter: () -> Void = {}
    private var holdTimer: Timer?
    /// A key was used inside the list, so letting go no longer means an ordinary paste.
    var touched: () -> Void = {}
    /// ⌘V waits a moment before it opens the list, so a normal ⌘V stays a normal ⌘V.
    private var waiting: Timer?
    private static let patience = 0.25

    /// Ends the wait. Returns false when there was none.
    private func stopWaiting() -> Bool { defer { waiting?.invalidate(); waiting = nil }; return waiting != nil }

    private func openNow() {
        send(.trigger(reverse: false))
        // Longer on the opening press, which people hold while they look at the list.
        if swallowed.contains(KeyCombo.open.code) { startHold(after: max(0.35, markDelay)) }
    }

    private var tap: CFMachPort?
    private var swallowed = Set<Int64>()
    var isRunning: Bool { tap != nil }

    private enum Key {
        static let p: Int64 = 35, f: Int64 = 3, x: Int64 = 7, d: Int64 = 2, m: Int64 = 46, o: Int64 = 31, s: Int64 = 1, z: Int64 = 6, r: Int64 = 15, a: Int64 = 0, u: Int64 = 32, w: Int64 = 13, e: Int64 = 14, t: Int64 = 17, n: Int64 = 45, tab: Int64 = 48
        static let space: Int64 = 49, delete: Int64 = 51, esc: Int64 = 53, enter: Int64 = 36, padEnter: Int64 = 76
        static let h: Int64 = 4, j: Int64 = 38, k: Int64 = 40, l: Int64 = 37
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
    }

    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, ref in
            let tap = Unmanaged<HotkeyTap>.fromOpaque(ref!).takeUnretainedValue()
            // The source is on the main run loop, so this is always the main thread.
            let pass = MainActor.assumeIsolated { tap.handle(type, event) }
            return pass ? Unmanaged.passUnretained(event) : nil
        }, userInfo: me) else { return false }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Returns true when the event should reach the active app.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let flags = event.flags
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // Key-ups may have been missed. Closing is safer than pasting something unasked.
            swallowed.removeAll()
            holdTimer?.invalidate()
            _ = stopWaiting()
            if isOpen() { send(.cancel) }
            return true
        case .flagsChanged:
            guard !flags.isSuperset(of: KeyCombo.open.held) else { return true }
            if stopWaiting() { Self.postPaste() }
            // Pasting waits until ⌥ is up, or the app could see ⌥⌘V.
            if queueArmed { queueArmed = false; queueNext() }
            if isOpen() { holdTimer?.invalidate(); send(.modifierReleased) }
            return true
        case .keyUp:
            if code == KeyCombo.open.code { holdTimer?.invalidate() }
            return swallowed.remove(code) == nil
        case .keyDown:
            break
        default:
            return true
        }

        let opening = KeyCombo.open.matches(code, flags)
        if waiting != nil {
            if opening {
                swallowed.insert(code)
                // A second tap means the list is wanted now.
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { _ = stopWaiting(); openNow(); touched(); startHold(after: markDelay); send(.trigger(reverse: false)) }
                return false
            }
            // Another shortcut straight after, such as ⌘S. The paste has to come first.
            _ = stopWaiting()
            Self.postPaste()
        }
        let others = flags.intersection([.maskCommand, .maskControl]).subtracting(isOpen() ? KeyCombo.open.held : [])
        guard isOpen() else {
            // A key that closed the list and is still down must not go on in the app behind it.
            if code != KeyCombo.open.code, swallowed.contains(code), event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return false }
            if isQueueActive() {
                if code == Key.esc, others.isEmpty { queueCancel(); swallowed.insert(code); return false }
                if opening { queueArmed = true; swallowed.insert(code); return false }
                // Always with ⌥, whatever key opens the list, because ⌘S and ⌘Z belong to the app with the form.
                if others.isEmpty, flags.contains(.maskAlternate), !flags.contains(.maskShift), code == Key.s || code == Key.z {
                    if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { code == Key.s ? queueSkip() : queueBack() }
                    swallowed.insert(code)
                    return false
                }
            }
            if let k = padKey, code == k.code, flags.contains(.maskAlternate) == k.option, flags.contains(.maskCommand) == k.command,
               flags.contains(.maskControl) == k.control, flags.contains(.maskShift) == k.shift {
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { togglePad() }
                swallowed.insert(code)
                return false
            }
            guard opening else { return true }
            swallowed.insert(code)
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
            if KeyCombo.open.isPaste {
                let t = Timer(timeInterval: Self.patience, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { if let self, self.stopWaiting() { self.openNow() } }
                }
                RunLoop.main.add(t, forMode: .common)
                waiting = t
            } else { openNow() }
            return false
        }
        let extra = KeyCombo.open.clearing.flag
        if code == Key.delete, flags.contains(extra), !KeyCombo.open.held.contains(extra), others.subtracting(extra).isEmpty, !isSearching() {
            swallowed.insert(code)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { send(.cancel); clear() }
            return false
        }
        // System shortcuts such as ⌘Tab keep working and dismiss the ring.
        guard others.isEmpty else { send(.cancel); return true }
        swallowed.insert(code)
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if !(repeating && code == KeyCombo.open.code) { touched() }
        if let input = input(code, event, repeating) { send(input) }
        return false
    }

    private func input(_ code: Int64, _ event: CGEvent, _ repeating: Bool) -> RingMachine.Input? {
        switch code {
        case Key.left, Key.up: return .previous
        case Key.right, Key.down: return .next
        case Key.esc: return .cancel
        case Key.enter, Key.padEnter: return repeating ? nil : .confirm
        default: break
        }
        if isSearching() {
            if code == Key.delete { return .backspace }
            if code == Key.tab { cycleFilter(); return nil }
            // ⌥ is often still held, and would turn "a" into "å".
            guard let s = NSEvent(cgEvent: event)?.charactersIgnoringModifiers, !s.isEmpty,
                  s.unicodeScalars.allSatisfy({ $0.value >= 32 && !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
            return .type(s)
        }
        // Kept free for Vim users, so these never do anything else.
        switch code {
        case Key.h, Key.k: return vimKeys ? .previous : nil
        case Key.j, Key.l: return vimKeys ? .next : nil
        default: break
        }
        // Holding a key must not delete a run of items or spin the ring.
        guard !repeating else { return nil }
        let back = shiftGoesBack && !KeyCombo.open.shift && event.flags.contains(.maskShift)
        /// The key that opened a list moves through it.
        func list(_ input: RingMachine.Input, _ p: RingMachine.Pane) -> RingMachine.Input { back && pane() == p ? .previous : input }
        switch code {
        case KeyCombo.open.code:
            startHold(after: markDelay)
            return .trigger(reverse: back)
        case Key.x: return list(.tools, .tools)
        case Key.d: return list(.details, .details)
        case Key.s: return list(.snippets, .snippets)
        case Key.a: return list(.ai, .ai)
        case Key.r: queue(); return nil
        case Key.n: note(); return nil
        case Key.w: links(); return nil
        case Key.z: undo(); return nil
        case Key.m: if markDelay > 0 { mark() }; return nil
        case Key.o: open(); return nil
        case Key.tab: tool(.fit); return nil
        case Key.u: tool(.keepKeys); return nil
        case Key.e: tool(.example); return nil
        case Key.t: tool(.trail); return nil
        case Key.space: return .togglePreview
        case Key.delete: return .delete
        case Key.p: return .pin
        case Key.f: return .beginSearch
        default:
            // By character, because these sit in different places on different keyboards.
            // Keyboards for other scripts may have neither, so there the place counts.
            let typed = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
            switch typed.allSatisfy(\.isASCII) && !typed.isEmpty ? typed : code == 42 ? "|" : code == 44 ? "?" : code == 47 ? "." : "" {
            case "|", "\\": tool(.pipe)
            case "?", "/": return .keys
            case ".": tool(.again)
            default: break
            }
            return nil
        }
    }

    /// Moving happens on key down with no wait. Only marking needs a hold.
    private func startHold(after delay: TimeInterval, first: Bool = true) {
        holdTimer?.invalidate()
        guard markDelay > 0 else { return }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen(), self.hold(first) else { return }
                // A slower start also means a slower run, so letting go in time stays easy.
                self.startHold(after: max(0.22, self.markDelay * 0.6), first: false)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        holdTimer = t
    }

    static func postPaste() {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)
            e?.flags = .maskCommand
            // Posted past session taps so other clipboard tools do not intercept it.
            e?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}
