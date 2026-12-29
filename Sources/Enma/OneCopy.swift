import AppKit

/// Two running copies would both answer ⌥V and paste twice. The one opened last stays, because it is the one the user asked for.
@MainActor enum OneCopy {
    /// False when an older copy will not quit, for example while Homebrew is installing.
    static func claim() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        // It still has to save its history and the scratchpad, and this copy must not read them before that.
        let end = Date().addingTimeInterval(4)
        while others.contains(where: { kill($0.processIdentifier, 0) == 0 }) {
            guard Date() < end else { return false }
            usleep(20_000)
        }
        return true
    }
}
