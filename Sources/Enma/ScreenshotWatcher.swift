import AppKit
import EnmaCore

/// Puts each new screenshot on the clipboard. The picture stays where macOS saved it.
@MainActor final class ScreenshotWatcher {
    private let folder: URL
    private var known: Set<String>
    private var source: DispatchSourceFileSystemObject?

    static var folder: URL {
        UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    init?() {
        folder = Self.folder
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        known = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    deinit { source?.cancel() }

    private func scan() {
        guard let now = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let new = Set(now).subtracting(known)
        known = Set(now)
        for name in new where !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            // macOS tags its own screenshots, so other files saved here are ignored.
            guard getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 else { continue }
            let item = NSPasteboardItem()
            item.setData(url.dataRepresentation, forType: .fileURL)
            if FileKind.of(url.path) == .image, let rep = NSImage(contentsOf: url)?.tiffRepresentation,
               let png = NSBitmapImageRep(data: rep)?.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
        }
    }
}
