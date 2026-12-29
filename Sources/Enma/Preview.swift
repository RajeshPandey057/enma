import AppKit
import AVFoundation
import PDFKit
import QuickLookThumbnailing
import EnmaCore
import SwiftUI

enum Preview {
    struct Entry { let name: String; let isFolder: Bool }
    case none, masked, missing
    case text(String)
    case code(AttributedString)
    case link(String)
    case color(String)
    case image(NSImage)
    case pdf(PDFDocument)
    case video(URL)
    case folder([Entry], total: Int)
    case other(String, NSImage?)

    static let textLimit = 20_000
    /// More than fits in the preview. The rest follows once the selection rests, so moving stays quick.
    private static let firstLook = 1_500

    /// Available at once from metadata, so the preview never lags behind the selection.
    @MainActor static func quick(_ i: ClipItem) -> Preview {
        if i.sensitive { return .masked }
        switch i.kind {
        case .text: return .text(String(i.text.prefix(firstLook)))
        case .code: return .code(colored(String(i.text.prefix(firstLook))))
        case .link: return .link(i.text)
        case .color: return .color(i.text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .image, .pdf: return i.thumbnail.flatMap(NSImage.init(data:)).map(Preview.image) ?? .none
        case .file: return .none
        }
    }

    /// Read only when the preview is open. Files are read in place and never copied.
    @MainActor static func full(_ i: ClipItem, _ store: HistoryStore) async -> Preview? {
        guard !i.sensitive else { return nil }
        switch i.kind {
        case .link, .color: return nil
        case .text, .code:
            guard i.text.utf16.count > firstLook else { return nil }
            let s = i.text.count < 4000 ? i.text : store.payload(for: i.id)?.string ?? i.text
            let cut = String(s.prefix(textLimit))
            return i.kind == .code ? .code(colored(cut)) : .text(cut)
        case .image: return store.payload(for: i.id)?.first(PasteType.png).flatMap(NSImage.init(data:)).map(Preview.image)
        case .pdf: return store.payload(for: i.id)?.first(PasteType.pdf).flatMap(PDFDocument.init(data:)).map(Preview.pdf)
        case .file: return await file(i.filePaths.first ?? "")
        }
    }

    @MainActor private static func file(_ path: String) async -> Preview {
        let url = URL(fileURLWithPath: path)
        let kind = await Task.detached { FileKind.of(path) }.value
        switch kind {
        case .missing: return .missing
        case .folder:
            let entries = await Task.detached { () -> [Entry] in
                let all = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
                return all.map { Entry(name: $0.lastPathComponent, isFolder: (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) }
                    .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }.value
            return .folder(Array(entries.prefix(200)), total: entries.count)
        case .image:
            let image = await Task.detached { () -> CGImage? in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1800,
                ] as CFDictionary)
            }.value
            return (image.map { NSImage(cgImage: $0, size: .zero) } ?? NSImage(contentsOf: url)).map(Preview.image) ?? .other(path, nil)
        case .pdf: return PDFDocument(url: url).map(Preview.pdf) ?? .other(path, nil)
        case .text:
            let s = await Task.detached { FileKind.readText(path, limit: textLimit) }.value ?? ""
            return .code(colored(s, ext: url.pathExtension))
        case .video:
            if (try? await AVURLAsset(url: url).load(.isPlayable)) == true { return .video(url) }
            return await thumbnail(path)
        case .other: return await thumbnail(path)
        }
    }

    @MainActor private static func thumbnail(_ path: String) async -> Preview {
        let r = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 800, height: 600), scale: 2, representationTypes: .thumbnail)
        let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage
        return .other(path, image ?? NSWorkspace.shared.icon(forFile: path))
    }

    private static func colored(_ s: String, ext: String = "") -> AttributedString {
        let out = NSMutableAttributedString(string: s)
        for (range, token) in Highlighter.tokens(s, ext: ext) {
            let color: Color = switch token {
            case .comment: Ink.dim
            case .string: Ink.green
            case .number: Ink.orange
            case .keyword: Ink.magenta
            }
            out.addAttribute(.foregroundColor, value: NSColor(color), range: range)
        }
        return (try? AttributedString(out, including: \.appKit)) ?? AttributedString(s)
    }
}
