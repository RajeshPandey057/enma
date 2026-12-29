import AppKit

let app = NSApplication.shared
let args = CommandLine.arguments
#if DEBUG
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    // Renders the ring with sample data. Never touches the clipboard, keychain or history.
    MainActor.assumeIsolated { Demo.snapshot(to: URL(fileURLWithPath: args[i + 1], isDirectory: true)) }
    exit(0)
}
#endif
do {
    // "--store <folder>" runs with a throwaway key and history, for testing beside a real one.
    let scratch = args.firstIndex(of: "--store").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1], isDirectory: true) : nil }
    let delegate = MainActor.assumeIsolated { AppDelegate(scratch: scratch) }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
