import AppKit
import Carbon.HIToolbox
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

/// A key macOS watches for Enma, so nothing has to listen to the keyboard in the meantime.
struct HotKey: Equatable {
    let code: Int64, flags: CGEventFlags
    private static let carbon: [(CGEventFlags, Int)] = [(.maskCommand, cmdKey), (.maskShift, shiftKey), (.maskAlternate, optionKey), (.maskControl, controlKey)]
    var modifiers: UInt32 { Self.carbon.reduce(0) { flags.contains($1.0) ? $0 | UInt32($1.1) : $0 } }
    /// Says which key it was by itself, because the keys can change while a press is on its way.
    var id: UInt32 { UInt32(code) << 16 | modifiers }
    init(_ code: Int64, _ flags: CGEventFlags) { self.code = code; self.flags = flags }
    init(id: UInt32) { self.init(Int64(id >> 16), Self.carbon.reduce([]) { id & UInt32($1.1) != 0 ? $0.union($1.0) : $0 }) }
}

/// Enma's keys. The keyboard is listened to only while the list is open, a key is still down or items are pasted one by one.
/// The rest of the time macOS watches for the opening key and the scratchpad key.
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
    private var swallowed = Set<Int64>() { didSet { owed.formIntersection(swallowed) } }
    /// Keys macOS saw go down as a hot key. It has to see them come up too, or it ignores the next press.
    private var owed = Set<Int64>()
    private(set) var isRunning = false
    /// Called when macOS no longer lets Enma listen, because the permission was taken away.
    var lost: () -> Void = {}

    // What it needs from macOS, so tests can run with no permission and no real keys.
    /// Starts listening and returns how to stop, or nil without the permission.
    lazy var listen: () -> (() -> Void)? = { [unowned self] in makeTap() }
    /// Asks macOS to watch for these keys and returns how to stop, or nil when one of them is taken.
    lazy var register: ([HotKey]) -> (() -> Void)? = { [unowned self] in watch($0) }
    var flagsNow: () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }
    var isDown: (Int64) -> Bool = { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    var isSecure: () -> Bool = { IsSecureEventInputEnabled() }
    var pass: (HotKey) -> Void = { key in
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key.code), keyDown: down)
            e?.flags = key.flags
            e?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    private var stopListening: (() -> Void)?
    /// Nil when macOS does not watch for the keys. Then Enma always listens.
    private var stopWatching: (() -> Void)?
    private var watched: [HotKey] = []
    private var watcher: EventHandlerRef?
    /// Presses in this time were handled already, or were meant for something else.
    private var seen: ClosedRange<TimeInterval> = 0...0
    private var limit: Timer?
    private static let longest = 5.0

    private enum Key {
        static let p: Int64 = 35, f: Int64 = 3, x: Int64 = 7, d: Int64 = 2, m: Int64 = 46, o: Int64 = 31, s: Int64 = 1, z: Int64 = 6, r: Int64 = 15, a: Int64 = 0, u: Int64 = 32, w: Int64 = 13, e: Int64 = 14, t: Int64 = 17, n: Int64 = 45, tab: Int64 = 48
        static let space: Int64 = 49, delete: Int64 = 51, esc: Int64 = 53, enter: Int64 = 36, padEnter: Int64 = 76
        static let h: Int64 = 4, j: Int64 = 38, k: Int64 = 40, l: Int64 = 37
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
    }

    func start() -> Bool {
        guard !isRunning else { return true }
        // Only works with the permission, so it is also the check for it. The first time is slow, and this gets it done.
        guard startListening() else { return false }
        isRunning = true
        keysChanged()
        return true
    }

    /// Call after a change to the opening key or the scratchpad key.
    func keysChanged() {
        guard isRunning else { return }
        let keys = wanted
        if keys != watched {
            stopWatching?()
            stopWatching = keys.isEmpty ? nil : register(keys)
            // Left empty after a failure, so the next change tries again.
            watched = stopWatching == nil ? [] : keys
        }
        settle()
    }

    private var wanted: [HotKey] {
        let open = KeyCombo.open
        // macOS would keep every ordinary ⌘V from the app.
        guard !open.isPaste else { return [] }
        var keys = [CGEventFlags(), .maskShift].map { open.held.union($0) }.filter { open.matches(open.code, $0) }.map { HotKey(open.code, $0) }
        if let k = padKey.map({ HotKey($0.code, $0.held.union($0.shift ? .maskShift : [])) }), !keys.contains(k) { keys.append(k) }
        return keys
    }

    private var isBusy: Bool { stopWatching == nil || isOpen() || waiting != nil || queueArmed || isQueueActive() }

    /// Starts or stops listening, whichever fits now. Call when the list or the queue opened or closed.
    func settle() {
        guard isRunning else { return }
        if isBusy || swallowed.isEmpty { limit?.invalidate(); limit = nil }
        if isBusy {
            if !startListening() { lose() }
        } else if swallowed.isEmpty {
            // Not at once, because the listener may still have to answer for the key it is handling.
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let stop = self.stopListening, !self.isBusy, self.swallowed.isEmpty else { return }
                    stop()
                    self.stopListening = nil
                    self.seen = self.seen.lowerBound...GetCurrentEventTime()
                }
            }
        } else if limit == nil {
            // A key-up can get lost, and that must not keep Enma listening.
            let t = Timer(timeInterval: Self.longest, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.swallowed.removeAll(); self?.settle() }
            }
            RunLoop.main.add(t, forMode: .common)
            limit = t
        }
    }

    private func startListening() -> Bool {
        guard stopListening == nil else { return true }
        stopListening = listen()
        seen = GetCurrentEventTime()...(.infinity)
        return stopListening != nil
    }

    private func lose() {
        isRunning = false
        stopWatching?()
        stopWatching = nil
        watched = []
        swallowed.removeAll()
        lost()
    }

    /// macOS saw one of the keys. From here it goes the same way as a key Enma heard itself.
    func pressed(_ key: HotKey, at time: TimeInterval) {
        let now = GetCurrentEventTime(), time = time > 0 && time < now ? time : now
        guard isRunning, !seen.contains(time) else { return }
        // Password fields hide the keyboard from Enma, so the list could not be used there. The field gets the key instead.
        if isSecure() { giveBack(key); return }
        guard startListening() else { lose(); return }
        // Whatever was let go before Enma listened is never heard, so it is looked up.
        let flags = flagsNow(), down = isDown(key.code), released = !flags.isSuperset(of: key.flags.subtracting(.maskShift))
        // Enma was stuck for a while. Pasting this late could end up anywhere.
        if released, now - time > 1 { settle(); return }
        func act(_ type: CGEventType, _ flags: CGEventFlags) {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key.code), keyDown: type == .keyDown) else { return }
            e.flags = flags
            _ = handle(type, e)
        }
        act(.keyDown, key.flags)
        if down { owed.formUnion(swallowed.intersection([key.code])) } else { act(.keyUp, flags) }
        if released {
            act(.flagsChanged, flags)
            // A second press that waited behind this one belonged to the same list, so it must not open another.
            seen = 0...seen.upperBound
        }
    }

    /// Sends the key on to the app. The watching pauses for it, or macOS would hand it straight back.
    private func giveBack(_ key: HotKey) {
        stopWatching?()
        stopWatching = nil
        watched = []
        pass(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.keysChanged() }
    }

    private func watch(_ keys: [HotKey]) -> (() -> Void)? {
        if watcher == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, event, ref in
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
                let tap = Unmanaged<HotkeyTap>.fromOpaque(ref!).takeUnretainedValue(), key = HotKey(id: id.id), time = GetEventTime(event)
                // Carbon events are always handed out on the main thread.
                MainActor.assumeIsolated { tap.pressed(key, at: time) }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &watcher)
        }
        guard watcher != nil else { return nil }
        var refs: [EventHotKeyRef] = []
        for key in keys {
            var ref: EventHotKeyRef?
            // Exclusive, so no other app acts on the same press, and so this fails when another app has the key.
            guard RegisterEventHotKey(UInt32(key.code), key.modifiers, EventHotKeyID(signature: 0x456E_6D61, id: key.id), GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref else {
                refs.forEach { UnregisterEventHotKey($0) }
                return nil
            }
            refs.append(ref)
        }
        return { refs.forEach { UnregisterEventHotKey($0) } }
    }

    private func makeTap() -> (() -> Void)? {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, ref in
            let tap = Unmanaged<HotkeyTap>.fromOpaque(ref!).takeUnretainedValue()
            // The source is on the main run loop, so this is always the main thread.
            let pass = MainActor.assumeIsolated { tap.handle(type, event) }
            return pass ? Unmanaged.passUnretained(event) : nil
        }, userInfo: me) else { return nil }
        tap = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return { [weak self] in
            // Taken away, not only turned off, or macOS goes on showing that Enma uses the keyboard.
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(port)
            self?.tap = nil
        }
    }

    /// Returns true when the event should reach the active app.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        defer { settle() }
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
            let isOwed = owed.contains(code)
            return swallowed.remove(code) == nil || isOwed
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
