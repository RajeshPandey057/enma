import Foundation
import UniformTypeIdentifiers

public enum FileKind: Equatable, Sendable {
    case missing, folder, image, video, pdf, text, other

    public static func of(_ path: String) -> FileKind {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return .missing }
        let url = URL(fileURLWithPath: path)
        let type = UTType(filenameExtension: url.pathExtension)
        if isDir.boolValue { return type?.conforms(to: .package) == true ? .other : .folder }
        if type?.conforms(to: .pdf) == true { return .pdf }
        if type?.conforms(to: .image) == true { return .image }
        // Looked at before video because macOS thinks a TypeScript .ts file is an MPEG stream.
        if readText(path, limit: 4096) != nil { return .text }
        if type?.conforms(to: .audiovisualContent) == true { return .video }
        return .other
    }

    /// Nil for binary files.
    public static func readText(_ path: String, limit: Int) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: limit) ?? Data(), !data.contains(0) else { return nil }
        // The cut may land inside a character, so drop up to three trailing bytes.
        for n in 0...min(3, data.count) { if let s = String(data: data.dropLast(n), encoding: .utf8) { return s } }
        return nil
    }
}

/// Names for items saved as files.
public enum SaveName {
    public static func make(_ title: String, _ ext: String) -> String {
        let words = title.replacing(#"[^\p{L}\p{N} ._-]+"#) { _ in " " }.replacing(#"\s+"#) { _ in " " }
        // A leading dot would hide the file.
        let name = String(words.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
        return (name.isEmpty ? "Copied" : name) + "." + ext
    }

    public static func free(_ name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var u = folder.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(base) \(n).\(ext)"); n += 1 }
        return u
    }
}
