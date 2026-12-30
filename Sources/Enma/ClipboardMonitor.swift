import AppKit
import EnmaCore

/// What the user allows in System Settings, Privacy & Security.
enum ClipboardAccess {
    case fine, asks, denied
    static func of(_ pb: NSPasteboard) -> Self {
        guard #available(macOS 15.4, *) else { return .fine }
        return switch pb.accessBehavior { case .alwaysDeny: .denied; case .ask: .asks; default: .fine }
    }
    static func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") { NSWorkspace.shared.open(u) }
    }
}

/// macOS has no clipboard notification, so the change counter is polled.
@MainActor final class ClipboardMonitor {
    private let store: HistoryStore
    private let prefs: Preferences
    private let pb: NSPasteboard
    private var seen: Int
    private var emptied = -1
    private var misses = 0
    private var reading = false
    private let queue = DispatchQueue(label: "clipboard", qos: .userInitiated)
    /// How long the main thread waits for a read. An ordinary copy takes a few milliseconds.
    var patience = 0.05
    private var timer: Timer?
    private var lastCaptured: UUID?
    var onCapture: () -> Void = {}
    var isPadFocused: () -> Bool = { false }
    var checkAccess: () -> ClipboardAccess
    var access: ClipboardAccess { checkAccess() }

    init(store: HistoryStore, prefs: Preferences, pasteboard: NSPasteboard = .general) {
        self.store = store; self.prefs = prefs; pb = pasteboard
        // Whatever was copied before launch is left alone.
        seen = pb.changeCount
        checkAccess = { ClipboardAccess.of(pasteboard) }
    }

    func start() {
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Also called when the ring opens, so a copy made a moment earlier is present.
    func poll() {
        // Even asking for the counter can wait for a read that is still going on.
        guard !reading else { return }
        let count = pb.changeCount
        guard count != seen else { return }
        // Blocked, everything reads as empty. Not marked as seen, so the current copy is kept once it is allowed.
        guard access != .denied else { return }
        if Shortcuts.testing || count == Shortcuts.restored { seen = count; return }
        guard !prefs.paused else { seen = count; lastCaptured = nil; return }
        let app = isPadFocused() ? NSRunningApplication.current : NSWorkspace.shared.frontmostApplication
        let from = (name: app?.localizedName, id: app?.bundleIdentifier)
        let excluded = from.id.map(prefs.excluded.contains) ?? false, detect = prefs.detectSecrets, keep = prefs.keepPasswords
        let manager = from.id.map(Preferences.passwordApps.contains) ?? false

        // A copy from a phone is fetched over the air while it is read, which can take many seconds.
        // So reading never holds up the main thread, where the keys are handled, for more than a moment.
        reading = true
        let box = Box(pb), done = DispatchSemaphore(value: 0)
        queue.async {
            box.found = Self.look(box.pb, from, excluded: excluded, detect: detect, keep: keep, manager: manager)
            done.signal()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.take(box, count) } }
        }
        if done.wait(timeout: .now() + patience) == .success { take(box, count) }
    }

    private enum Found { case empty(remote: Bool), ignored, clip(ClipItem, ClipPayload) }
    private final class Box: @unchecked Sendable {
        let pb: NSPasteboard
        var found: Found?
        init(_ pb: NSPasteboard) { self.pb = pb }
    }

    nonisolated private static func look(_ pb: NSPasteboard, _ from: (name: String?, id: String?), excluded: Bool, detect: Bool, keep: Bool, manager: Bool) -> Found {
        let remote = pb.types?.contains(.init(PasteType.remote)) == true
        if excluded, !remote { return .ignored }
        if ClipReader.isEmpty(pb) { return .empty(remote: remote) }
        // The app in front has nothing to do with a copy made on another device.
        return ClipReader.read(pb, sourceName: remote ? "Another device" : from.name, sourceBundleID: remote ? nil : from.id,
                               detectSecrets: detect, keepPasswords: keep, fromPasswordApp: manager && !remote).map { .clip($0.0, $0.1) } ?? .ignored
    }

    private func take(_ box: Box, _ count: Int) {
        guard let found = box.found else { return }
        box.found = nil
        reading = false
        // Something newer was copied, or written by us, during the read. The next poll handles it.
        guard pb.changeCount == count, seen != count else { return }
        if case .empty(let remote) = found {
            // Apps clear first and write a moment later, and only the clearing changes the count. So this is not "seen" yet.
            if emptied != count { emptied = count; misses = 0; forgetIfStillEmpty() }
            // Each look at another device's copy asks that device again, so give up when it does not answer.
            misses += 1
            if remote, misses >= 4 { seen = count }
            return
        }
        seen = count
        lastCaptured = nil
        guard case .clip(let item, let payload) = found else { return }
        store.add(item, payload: payload)
        lastCaptured = store.items.first?.id
        store.prune(prefs.retention)
        onCapture()
    }

    /// Apps also empty the clipboard for an instant before writing, so wait to see if it stays empty.
    private func forgetIfStillEmpty() {
        guard let id = lastCaptured else { return }
        let count = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.pb.changeCount == count, self.lastCaptured == id,
                  self.store.items.first(where: { $0.id == id })?.shouldForgetAfterClear() == true else { return }
            // Password managers do this, so it was most likely a password.
            if self.prefs.keepPasswords { self.store.hide(id) } else { self.store.delete([id]) }
        }
    }

    /// False once another app, or the user, has copied something newer.
    var isLastWriteOurs: Bool { pb.changeCount == seen }

    /// True while the clipboard still holds this item exactly as another device sent it.
    func stillHolds(_ item: ClipItem) -> Bool {
        lastCaptured == item.id && pb.changeCount == seen && pb.types?.contains(.init(PasteType.remote)) == true
    }

    var count: Int { pb.changeCount }
    /// Puts something new on the clipboard as if it had been copied, so it also enters the history.
    func offer(_ payload: ClipPayload) { ClipReader.write(payload, to: pb) }

    func put(_ payload: ClipPayload) -> Bool {
        lastCaptured = nil
        let ok = ClipReader.write(payload, to: pb)
        seen = pb.changeCount
        return ok
    }
}
