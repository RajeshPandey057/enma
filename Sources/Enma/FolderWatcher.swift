import CoreServices
import Foundation

/// Tells when something in a folder changes. Costs nothing while nothing does.
@MainActor final class FolderWatcher {
    private let changed: () -> Void
    private nonisolated(unsafe) var stream: FSEventStreamRef?

    init(_ folders: [URL], changed: @escaping () -> Void) {
        self.changed = changed
        let paths = Set(folders.map(\.path)).filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            let me = Unmanaged<FolderWatcher>.fromOpaque(info!).takeUnretainedValue()
            // Delivered on the main queue, set below.
            MainActor.assumeIsolated { me.changed() }
        }, &context, Array(paths) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }
    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
