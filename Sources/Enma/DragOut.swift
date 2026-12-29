import AppKit
import EnmaCore
import SwiftUI

/// Lets a picture or file be dragged from the floating window to places that take no paste, such as an upload box.
struct DragOut: NSViewRepresentable {
    let item: ClipItem
    /// Asked for when the drag starts, so nothing is written to disk before that.
    let files: @MainActor () -> [URL]

    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ v: Source, context: Context) {
        v.files = files
        v.picture = item.thumbnail.flatMap(NSImage.init(data:))
        v.toolTip = "Drag it to another app"
        v.setAccessibilityLabel("Drag \(item.title) to another app")
    }

    final class Source: NSView, NSDraggingSource {
        var files: @MainActor () -> [URL] = { [] }
        var picture: NSImage?
        private var pressed: NSPoint?

        // Otherwise the press would move the window.
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with e: NSEvent) { pressed = e.locationInWindow }
        override func mouseUp(with e: NSEvent) { pressed = nil }
        override func mouseDragged(with e: NSEvent) {
            guard let from = pressed, hypot(e.locationInWindow.x - from.x, e.locationInWindow.y - from.y) > 3 else { return }
            pressed = nil
            let urls = files().filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !urls.isEmpty else { NSSound.beep(); return }
            let at = convert(e.locationInWindow, from: nil)
            let items = urls.enumerated().map { i, u -> NSDraggingItem in
                let image = urls.count == 1 ? picture ?? NSWorkspace.shared.icon(forFile: u.path) : NSWorkspace.shared.icon(forFile: u.path)
                let k = min(1, 96 / max(image.size.width, image.size.height, 1)), size = NSSize(width: image.size.width * k, height: image.size.height * k)
                let d = NSDraggingItem(pasteboardWriter: u as NSURL), step = CGFloat(min(i, 5)) * 6
                d.setDraggingFrame(NSRect(x: at.x - size.width / 2 + step, y: at.y - size.height / 2 - step, width: size.width, height: size.height), contents: image)
                return d
            }
            beginDraggingSession(with: items, event: e, source: self)
        }
        // Only ever a copy: dragging must not move the user's own file.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }

    /// The item's own files, or a copy of the picture written for the drag. Copies are removed after an hour.
    @MainActor static func files(of item: ClipItem, _ store: HistoryStore) -> [URL] {
        switch item.kind {
        case .file: return item.filePaths.map { URL(fileURLWithPath: $0) }
        case .image, .pdf:
            let png = item.kind == .image
            guard let d = store.payload(for: item.id)?.first(png ? PasteType.png : PasteType.pdf) else { return [] }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            return [TempFiles.write(d, "\(png ? "Image" : "PDF") \(f.string(from: item.createdAt)).\(png ? "png" : "pdf")")].compactMap { $0 }
        default: return []
        }
    }
}
