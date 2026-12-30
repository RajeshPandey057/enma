import AppKit
import EnmaCore
import UniformTypeIdentifiers

/// Makes a new file from a copied picture or video, with programs the user has from Homebrew. The original is never changed.
@MainActor final class Convert {
    static let shared = Convert()
    enum Job: CaseIterable {
        case webp, smaller, gif
        var title: String { switch self { case .webp: "Convert to WebP"; case .smaller: "Smaller video"; case .gif: "Make a GIF" } }
        var icon: String { switch self { case .webp: "photo.badge.arrow.down"; case .smaller: "arrow.down.right.and.arrow.up.left"; case .gif: "photo.stack" } }
        var about: String { switch self { case .webp: "A small file for the web"; case .smaller: "MP4, at most 1920 px and 30 frames a second"; case .gif: "The first 60 seconds, at most 800 px wide" } }
        var brew: String { self == .webp ? "webp" : "ffmpeg" }
        var ext: String { switch self { case .webp: "webp"; case .smaller: "mp4"; case .gif: "gif" } }
    }
    struct Failure: Error { let text: String }

    /// By Homebrew name: the programs used here, and the rows they bring.
    nonisolated static let programs: [(brew: String, tools: Set<String>, titles: [String])] = [("webp", ["cwebp", "gif2webp"], ["Convert to WebP"]), ("ffmpeg", ["ffmpeg"], ["Smaller video", "Make a GIF"])]
    private(set) var working: String?
    private var process: Process?
    private var stopped = false

    nonisolated static func find(_ tool: String) -> URL? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", NSHomeDirectory() + "/.local/bin"].map { URL(fileURLWithPath: $0).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    nonisolated static func isMovie(_ path: String) -> Bool { FileKind.of(path) == .video && UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .movie) == true }
    nonisolated static func isPicture(_ path: String) -> Bool { FileKind.of(path) == .image && (path as NSString).pathExtension.lowercased() != "webp" }

    func stop() { stopped = true; process?.terminate() }

    /// Writes beside the original, or in Downloads when there is no file or its folder is closed. Returns the new file.
    func run(_ job: Job, file: String) async throws -> URL {
        let source = URL(fileURLWithPath: file), name = source.deletingPathExtension().lastPathComponent
        let made: URL
        switch job {
        case .webp where source.pathExtension.lowercased() == "gif":
            made = try await make(job, "gif2webp") { ["-quiet", "-mixed", "-q", "80", file, "-o", $0] }
        case .webp:
            guard let data = try? Data(contentsOf: source) else { throw Failure(text: "could not read \(source.lastPathComponent)") }
            made = try await webp(data)
        case .smaller, .gif:
            made = try await make(job, "ffmpeg") { Self.arguments(job, file, $0) }
        }
        if job == .smaller, Self.size(made) >= Self.size(source) { try? FileManager.default.removeItem(at: made); throw Failure(text: "it is already small") }
        return try place(made, job == .smaller ? name + " smaller.mp4" : "\(name).\(job.ext)", beside: source.deletingLastPathComponent())
    }
    func run(picture: Data) async throws -> URL { try place(try await webp(picture), "Copied.webp", beside: nil) }

    private func webp(_ data: Data) async throws -> URL {
        // Through macOS first, which reads every format, turns photos the right way up and leaves out where they were taken.
        let png = await Task.detached(priority: .userInitiated) { ImageEdit.size(data).flatMap { ImageEdit.resize(data, longestSide: max($0.width, $0.height)) } }.value
        guard let png, let input = TempFiles.write(png, "in.png") else { throw Failure(text: "could not read the picture") }
        defer { try? FileManager.default.removeItem(at: input.deletingLastPathComponent()) }
        return try await make(.webp, "cwebp") { ["-quiet", "-q", "85", "-sharp_yuv", "-metadata", "icc", input.path, "-o", $0] }
    }

    nonisolated static func arguments(_ job: Job, _ file: String, _ out: String) -> [String] {
        // Only local files, because a video file can name others to load.
        let start = ["-hide_banner", "-nostdin", "-loglevel", "error", "-protocol_whitelist", "file,pipe"]
        if job == .gif {
            return start + ["-t", "60", "-i", file, "-an", "-filter_complex", "[0:v:0]fps=12,scale='min(800,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", out]
        }
        func side(_ of: String) -> String { "'trunc(min(1,1920/max(iw,ih))*\(of)/2)*2'" }
        return start + ["-i", file, "-map", "0:v:0", "-map", "0:a:0?", "-vf", "scale=\(side("iw")):\(side("ih"))", "-fpsmax", "30", "-c:v", "libx264", "-crf", "28", "-pix_fmt", "yuv420p",
                        "-c:a", "aac", "-b:a", "128k", "-map_metadata", "-1", "-movflags", "+faststart", out]
    }

    private func make(_ job: Job, _ tool: String, _ arguments: (String) -> [String]) async throws -> URL {
        guard process == nil else { throw Failure(text: "still working on the last one") }
        guard let program = Self.find(tool) else { throw Failure(text: "needs \(job.brew): get it in Settings, under commands") }
        guard let slot = TempFiles.write(Data(), "out.\(job.ext)") else { throw Failure(text: "no room for a temporary file") }
        try? FileManager.default.removeItem(at: slot)
        let p = Process(), errors = Pipe()
        p.executableURL = program
        p.arguments = arguments(slot.path)
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = errors
        p.qualityOfService = job == .webp ? .userInitiated : .utility
        process = p; stopped = false; working = job.title
        defer { process = nil; working = nil }
        let words = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                guard (try? p.run()) != nil else { return done.resume(returning: nil) }
                let d = errors.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                done.resume(returning: String(decoding: d.suffix(2000), as: UTF8.self))
            }
        }
        guard words != nil, p.terminationStatus == 0, Self.size(slot) > 0 else {
            try? FileManager.default.removeItem(at: slot.deletingLastPathComponent())
            if stopped { throw Failure(text: "stopped") }
            throw Failure(text: "\(tool) could not do it" + (words?.split(whereSeparator: \.isNewline).last.map { ": \($0.prefix(120))" } ?? ""))
        }
        return slot
    }

    private func place(_ made: URL, _ name: String, beside folder: URL?) throws -> URL {
        defer { try? FileManager.default.removeItem(at: made.deletingLastPathComponent()) }
        for f in [folder, FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first].compactMap({ $0 }) {
            let to = SaveName.free(name, in: f)
            if (try? FileManager.default.moveItem(at: made, to: to)) != nil { return to }
        }
        throw Failure(text: "could not save it")
    }

    nonisolated static func size(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0 }
    nonisolated static func report(_ made: URL, was: Int) -> String {
        func s(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
        return "\(made.lastPathComponent), \(s(size(made)))" + (was > 0 ? " instead of \(s(was))" : "")
    }
}
