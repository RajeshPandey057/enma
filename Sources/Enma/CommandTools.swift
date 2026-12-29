import AppKit
import EnmaCore

/// Which command line programs are on this Mac, and installing the missing ones with Homebrew when the user asks.
@MainActor final class CommandTools: ObservableObject {
    static let shared = CommandTools()
    enum State: Equatable { case waiting, installing(String), failed(String) }
    @Published private(set) var installed = Set<String>()
    /// The first look takes a moment. Until then nothing is called missing.
    private(set) var looked = false
    /// By Homebrew name.
    @Published private(set) var states: [String: State] = [:]
    /// Nil hides everything that would need it.
    @Published private(set) var brew: URL?
    private let findBrew: () -> URL?
    private var queue: [(name: String, done: (Bool) -> Void)] = [], current: Process?

    init(findBrew: @escaping () -> URL? = { ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) } }) {
        self.findBrew = findBrew
        brew = findBrew()
    }

    /// Homebrew name, and the ready-made commands it brings.
    static let all: [(brew: String, tools: Set<String>, titles: [String])] = {
        var order: [String] = [], tools: [String: Set<String>] = [:], titles: [String: [String]] = [:]
        for r in Recipe.all { if let b = r.brew { if tools[b] == nil { order.append(b) }; tools[b, default: []].insert(r.tool); titles[b, default: []].append(r.title) } }
        for p in Convert.programs { if tools[p.brew] == nil { order.append(p.brew) }; tools[p.brew, default: []].formUnion(p.tools); titles[p.brew, default: []] += p.titles }
        return order.map { ($0, tools[$0]!, titles[$0]!) }
    }()
    var missing: [String] { Self.all.filter { !$0.tools.isSubset(of: installed) }.map(\.brew) }
    var isBusy: Bool { current != nil }
    func has(_ r: Recipe) -> Bool { r.brew == nil || installed.contains(r.tool) }

    /// Looks for the programs the way the user's own shell would. Only when a list of them is about to be shown.
    func refresh() async {
        brew = findBrew()
        let names = Self.all.reduce(into: Set<String>()) { $0.formUnion($1.tools) }.sorted()
        let found = await ShellCommand().run(names.map { "command -v \($0)" }.joined(separator: "\n"), input: "", in: nil, timeout: 5)
        guard !found.timedOut, let list = found.text else { return }
        let now = Set(list.split(separator: "\n").map { (String($0) as NSString).lastPathComponent })
        looked = true
        if now != installed { installed = now }
    }

    /// Only ever called from a button or a return key the user pressed. One at a time, because Homebrew locks itself.
    func install(_ names: [String], done: @escaping (Bool) -> Void = { _ in }) {
        guard brew != nil else { return done(false) }
        for n in names where Self.all.contains(where: { $0.brew == n }) {
            if let i = queue.firstIndex(where: { $0.name == n }) { let old = queue[i].done; queue[i].done = { old($0); done($0) }; continue }
            queue.append((n, done))
            states[n] = .waiting
        }
        next()
    }
    func stop() {
        let waiting = queue.dropFirst()
        queue = Array(queue.prefix(1))
        for q in waiting { states[q.name] = nil; q.done(false) }
        // Homebrew tidies up after an interrupt, as it does for ⌃C in a terminal.
        current?.interrupt()
    }

    private func next() {
        guard current == nil, let brew, let name = queue.first?.name else { return }
        states[name] = .installing("starting…")
        let p = Process(), pipe = Pipe()
        p.executableURL = brew
        p.arguments = ["install", "--formula", name]
        // The user has already said yes here, and other packages are none of Enma's business.
        p.environment = ProcessInfo.processInfo.environment.merging(["HOMEBREW_NO_ASK": "1", "NONINTERACTIVE": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "HOMEBREW_NO_EMOJI": "1", "HOMEBREW_NO_INSTALL_UPGRADE": "1",
                                                                     "PATH": brew.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        p.standardInput = FileHandle.nullDevice; p.standardOutput = pipe; p.standardError = pipe
        let log = Log()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let line = log.add(d)
            Task { @MainActor in if let line, case .installing? = self.states[name] { self.states[name] = .installing(line) } }
        }
        p.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            // The last words may still be on their way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.finished(name, ok, log.problem) } }
        }
        current = p
        do { try p.run() } catch { finished(name, false, error.localizedDescription) }
    }

    private func finished(_ name: String, _ ok: Bool, _ problem: String) {
        current = nil
        Task {
            await refresh()
            states[name] = ok ? nil : .failed(problem)
            let q = queue.isEmpty ? nil : queue.removeFirst()
            q?.done(ok)
            next()
        }
    }

    private final class Log: @unchecked Sendable {
        private var text = "", lock = NSLock()
        private var lines: [String] { text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        func add(_ d: Data) -> String? { lock.lock(); defer { lock.unlock() }; text = String((text + String(decoding: d, as: UTF8.self)).suffix(8000)); return lines.last.map { String($0.prefix(120)) } }
        var problem: String { lock.lock(); defer { lock.unlock() }; return lines.last { $0.hasPrefix("Error") } ?? lines.last ?? "Homebrew stopped." }
    }
}
