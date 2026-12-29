import AppKit

/// Windows with clipboard contents stay out of screen sharing and recordings.
/// Only a copy with a throwaway history, started by `scripts/showcase.sh`, may be filmed.
@MainActor enum Capture {
    static var sharing: NSWindow.SharingType = .none
    /// Windows that stay open. Higher when filmed, to be above the covered screen.
    static var level: NSWindow.Level { sharing == .none ? .floating : .popUpMenu }
}
