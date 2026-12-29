import Foundation
import EnmaCore

/// Reads text in copied pictures, one at a time in the background, so search can find it.
@MainActor final class ImageIndexer {
    private let store: HistoryStore
    private let prefs: Preferences
    /// Only pictures here are read from disk. Others could trigger a folder permission prompt.
    private let screenshots: URL?
    private var running = false

    init(store: HistoryStore, prefs: Preferences, screenshots: URL?) { self.store = store; self.prefs = prefs; self.screenshots = screenshots }

    func run() {
        guard prefs.readImages, !running else { return }
        running = true
        Task {
            while prefs.readImages, let item = store.items.first(where: { $0.imageText == nil && isReadable($0) }) {
                let data = item.kind == .image ? store.payload(for: item.id)?.first(PasteType.png)
                    : try? Data(contentsOf: URL(fileURLWithPath: item.filePaths[0]), options: .mappedIfSafe)
                let text = await Task.detached(priority: .utility) { data.flatMap(Transforms.recognizeText) }.value
                // An empty result is stored too, so the picture is not read again.
                store.setImageText(item.id, text ?? "")
            }
            running = false
        }
    }

    private func isReadable(_ i: ClipItem) -> Bool {
        if i.kind == .image { return true }
        guard i.kind == .file, i.filePaths.count == 1, let screenshots else { return false }
        let url = URL(fileURLWithPath: i.filePaths[0])
        return url.deletingLastPathComponent().standardizedFileURL == screenshots.standardizedFileURL && FileKind.of(url.path) == .image
    }
}
