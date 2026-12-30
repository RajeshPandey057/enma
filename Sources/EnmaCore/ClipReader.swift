import AppKit

/// Turns pasteboard contents into history items, and back.
public enum ClipReader {
    public static let maxBytes = 64 * 1024 * 1024

    public static func read(_ pb: NSPasteboard, sourceName: String? = nil, sourceBundleID: String? = nil,
                            detectSecrets: Bool = true, keepPasswords: Bool = true, fromPasswordApp: Bool = false) -> (ClipItem, ClipPayload)? {
        read((pb.pasteboardItems ?? []).map { item in
            let has = Set(item.types)
            return { has.contains(.init($0)) ? item.data(forType: .init($0)) : nil }
        }, types: Set((pb.types ?? []).map(\.rawValue)), sourceName: sourceName, sourceBundleID: sourceBundleID,
             detectSecrets: detectSecrets, keepPasswords: keepPasswords, fromPasswordApp: fromPasswordApp)
    }

    /// The same for contents from elsewhere. Each entry gives its data for a type, and is asked only for the types that are needed.
    static func read(_ entries: [(String) -> Data?], types: Set<String>, sourceName: String?, sourceBundleID: String?,
                     detectSecrets: Bool, keepPasswords: Bool, fromPasswordApp: Bool) -> (ClipItem, ClipPayload)? {
        guard types.isDisjoint(with: PasteType.passing) else { return nil }
        let password = fromPasswordApp || !types.isDisjoint(with: PasteType.passwordMarkers)
        guard keepPasswords || !password else { return nil }

        var total = 0
        var raw: [[String: Data]] = []
        let remote = types.contains(PasteType.remote)
        for data in entries {
            var entry: [String: Data] = [:]
            // A picture from another device can arrive as a file in a temporary folder that macOS empties. So the picture is kept, not the path.
            if remote, let address = data(PasteType.fileURL), let url = URL(dataRepresentation: address, relativeTo: nil),
               FileKind.of(url.path) == .image, let png = (try? Data(contentsOf: url)).flatMap(upright) {
                raw.append([PasteType.png: png])
                total += png.count
                guard total <= maxBytes else { return nil }
                continue
            }
            // Files are kept as their real path only. Finder also offers icon pictures, and storing
            // those, or the file itself, would grow the history for nothing.
            if let address = data(PasteType.fileURL), let url = URL(dataRepresentation: address, relativeTo: nil) {
                // Finder may give a "/.file/id=…" reference, which is useless as text.
                let real = (NSURL(dataRepresentation: address, relativeTo: nil).filePathURL ?? url).standardizedFileURL
                raw.append([PasteType.fileURL: real.dataRepresentation])
                continue
            }
            for type in PasteType.captured {
                // PNG is preferred; TIFF copies of the same picture are far larger.
                let converted = type == PasteType.tiff || PasteType.photos.contains(type)
                if converted, entry[PasteType.png] != nil { continue }
                guard let data = data(type), !data.isEmpty else { continue }
                if converted, let png = upright(data) {
                    entry[PasteType.png] = png
                } else if !PasteType.photos.contains(type) {
                    entry[type] = data
                }
            }
            total += entry.values.reduce(0) { $0 + $1.count }
            guard total <= maxBytes else { return nil }
            if !entry.isEmpty { raw.append(entry) }
        }
        guard !raw.isEmpty else { return nil }
        var payload = ClipPayload(items: raw)
        guard var item = describe(payload, sourceName, sourceBundleID, detectSecrets) else { return nil }
        if password, item.kind != .file {
            item.sensitive = true; item.password = true
            // Pasting puts it on the clipboard again, where other apps must still see that it is a password.
            payload.items[0][PasteType.concealed] = Data()
        }
        if !item.sensitive, item.kind != .file {
            item.page = Origin.page(entries.lazy.compactMap { $0(Origin.pageType) }.first)
            item.language = Origin.language(entries.lazy.compactMap { $0(Origin.customType) }.first)
            // The editor knows better than a guess from the text. A single word stays text.
            if let l = item.language, !["plaintext", "markdown"].contains(l), item.kind == .text, item.text.contains(where: \.isWhitespace) { item.kind = .code }
        }
        return (item, payload)
    }

    public static func isEmpty(_ pb: NSPasteboard) -> Bool {
        (pb.pasteboardItems ?? []).allSatisfy { item in item.types.allSatisfy { (item.data(forType: $0) ?? Data()).isEmpty } }
    }

    @discardableResult
    public static func write(_ payload: ClipPayload, to pb: NSPasteboard) -> Bool {
        pb.clearContents()
        return pb.writeObjects(payload.items.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: .init(type)) }
            return item
        })
    }

    /// Files, as Finder copies them. Fields that take only text get the path, where Finder would give the name.
    public static func files(_ paths: [String]) -> ClipPayload {
        ClipPayload(items: paths.map { [PasteType.fileURL: URL(fileURLWithPath: $0).dataRepresentation, PasteType.text: Data($0.utf8)] })
    }

    public static func text(_ s: String) -> ClipPayload { ClipPayload(items: [[PasteType.text: Data(s.utf8)]]) }

    private static func describe(_ p: ClipPayload, _ app: String?, _ bundle: String?, _ detect: Bool) -> ClipItem? {
        let files = p.items.compactMap { $0[PasteType.fileURL] }.compactMap { URL(dataRepresentation: $0, relativeTo: nil)?.path }
        func make(_ kind: ClipKind, _ title: String, text: String = "", sensitive: Bool = false, thumb: Data? = nil) -> ClipItem {
            ClipItem(kind: kind, title: title, text: text, sourceName: app, sourceBundleID: bundle, sensitive: sensitive,
                     byteCount: p.byteCount, fingerprint: p.fingerprint, thumbnail: thumb, filePaths: files)
        }
        if let first = files.first {
            let name = (first as NSString).lastPathComponent
            return make(.file, files.count == 1 ? name : "\(name) + \(files.count - 1) more", text: files.joined(separator: "\n"))
        }
        if let s = p.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""
            return make(Classifier.kind(of: s), String(line.prefix(200)), text: String(s.prefix(4000)),
                        sensitive: detect && Classifier.looksSensitive(s))
        }
        if let data = p.first(PasteType.png), let rep = NSBitmapImageRep(data: data) {
            return make(.image, "Image \(rep.pixelsWide) × \(rep.pixelsHigh)", thumb: thumbnail(data))
        }
        if p.first(PasteType.pdf) != nil { return make(.pdf, "PDF") }
        if let d = p.first(PasteType.url), let s = String(data: d, encoding: .utf8) { return make(.link, s, text: s) }
        return nil
    }

    /// The picture as PNG. Phone photos are often stored on their side with a note on how to turn them, and PNG readers ignore that note.
    static func upright(_ data: Data) -> Data? {
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let about = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let turn = about[kCGImagePropertyOrientation] as? Int, turn != 1,
           let w = about[kCGImagePropertyPixelWidth] as? Int, let h = about[kCGImagePropertyPixelHeight] as? Int,
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
             kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(w, h),
           ] as CFDictionary) { return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 360,
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
