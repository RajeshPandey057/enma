import AppKit
import EnmaCore

@MainActor final class SnippetStore: ObservableObject {
    @Published var all: [Snippet] { didSet { if all != oldValue { save() } } }
    @Published private(set) var saveFailed = false
    private let file: SnippetFile

    init(file: SnippetFile) { self.file = file; all = file.load() }

    func add(_ text: String) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        all.append(Snippet(name: line.isEmpty ? "New snippet" : String(line.prefix(30)), text: text))
    }
    private func save() {
        do { try file.save(all); saveFailed = false } catch { saveFailed = true }
    }
}
