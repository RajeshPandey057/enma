import AppKit
import EnmaCore
import Security

/// Keeps the app up to date from its releases on GitHub. Our own, because the usual framework is as large as the rest of the app.
/// A new version is used only when it is signed by the same developer as this one, so a tampered download is thrown away.
@MainActor final class Updater: ObservableObject {
    enum State: Equatable {
        case idle, checking, current, downloading(String), ready(String), failed(String)
    }
    struct Release: Equatable { let version: String, zip: URL }

    static let feed = URL(string: "https://api.github.com/repos/RajeshPandey057/enma/releases/latest")!
    static let page = URL(string: "https://github.com/RajeshPandey057/enma/releases/latest")!

    @Published private(set) var state = State.idle
    private let app: URL, version: String
    private let fetch: (URLRequest) async throws -> Data
    private let download: (URL) async throws -> URL
    private let trusted: (URL, URL) -> Bool
    private var waiting: URL?
    private var lastCheck: Date?
    private var busy = false

    init(app: URL = Bundle.main.bundleURL, version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
         fetch: @escaping (URLRequest) async throws -> Data = Updater.get, download: @escaping (URL) async throws -> URL = Updater.save,
         trusted: @escaping (URL, URL) -> Bool = Updater.sameDeveloper) {
        self.app = app; self.version = version; self.fetch = fetch; self.download = download; self.trusted = trusted
    }

    /// Builds that anyone made themselves have no developer to compare with, and are left alone.
    static var isPossible: Bool { team(of: Bundle.main.bundleURL) != nil }

    /// Once a day. A check that failed is tried again after an hour.
    func checkIfDue(now: Date = Date()) async {
        if case .ready = state { return }
        if let lastCheck, now.timeIntervalSince(lastCheck) < ({ if case .failed = state { 3600 } else { 86_400 } }()) { return }
        await check(now: now)
    }

    func check(now: Date = Date()) async {
        guard !busy else { return }
        if case .ready = state { return }
        busy = true
        defer { busy = false }
        lastCheck = now
        state = .checking
        do {
            var r = URLRequest(url: Self.feed, timeoutInterval: 20)
            r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            r.setValue("Enma", forHTTPHeaderField: "User-Agent")
            guard let new = Self.release(try await fetch(r)), Self.isNewer(new.version, than: version) else { state = .current; return }
            state = .downloading(new.version)
            waiting = try await prepare(new)
            state = .ready(new.version)
        } catch let p as Problem {
            state = .failed(p.rawValue)
        } catch {
            state = .failed("Could not reach GitHub.")
        }
    }

    enum Problem: String, Error {
        case damaged = "The download is damaged."
        case stranger = "The download is not signed by Enma's developer, so it was thrown away."
        case mixedUp = "The download is not the version it says it is."
        case place = "Enma cannot replace itself where it is now. Move it to Applications, or download the new version."
    }

    /// Unpacks beside the app, on the same disk, so that the swap at the end is one quick step.
    private func prepare(_ new: Release) async throws -> URL {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: app.deletingLastPathComponent().path), !app.path.contains("/AppTranslocation/"),
              let folder = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else { throw Problem.place }
        do {
            let zip = try await download(new.zip)
            defer { try? fm.removeItem(at: zip) }
            guard await runTool("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path], timeout: 60) != nil else { throw Problem.damaged }
            let fresh = folder.appendingPathComponent("Enma.app")
            guard let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")) else { throw Problem.damaged }
            guard trusted(fresh, app) else { throw Problem.stranger }
            guard info["CFBundleShortVersionString"] as? String == new.version else { throw Problem.mixedUp }
            return fresh
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    /// Puts the new version in place. True when it is there and can be opened.
    func install() -> Bool {
        guard case .ready = state, let fresh = waiting else { return false }
        // Checked again, because it may have waited on the disk for hours.
        guard trusted(fresh, app) else { state = .failed(Problem.stranger.rawValue); waiting = nil; return false }
        do {
            _ = try FileManager.default.replaceItemAt(app, withItemAt: fresh)
        } catch { state = .failed(Problem.place.rawValue); waiting = nil; return false }
        try? FileManager.default.removeItem(at: fresh.deletingLastPathComponent())
        waiting = nil
        state = .idle
        return true
    }

    /// The new copy asks this one to quit, and waits until the history is saved (`OneCopy`).
    func relaunch() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        c.activates = false
        NSWorkspace.shared.openApplication(at: app, configuration: c)
    }

    // MARK: Parts that need no app

    nonisolated static func release(_ json: Data) -> Release? {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let tag = o["tag_name"] as? String,
              o["draft"] as? Bool != true, o["prerelease"] as? Bool != true,
              let asset = (o["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == "Enma.zip" }),
              let address = asset["browser_download_url"] as? String, address.hasPrefix("https://github.com/RajeshPandey057/enma/"), let url = URL(string: address) else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, zip: url)
    }

    /// Only plain numbers count, so an odd tag is never taken for an update.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func numbers(_ s: String) -> [Int]? {
            let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    nonisolated private static func code(_ app: URL) -> SecStaticCode? {
        var c: SecStaticCode?
        return SecStaticCodeCreateWithPath(app as CFURL, [], &c) == errSecSuccess ? c : nil
    }
    nonisolated static func team(of app: URL) -> String? {
        var info: CFDictionary?
        guard let c = code(app), SecCodeCopySigningInformation(c, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
    /// Whether macOS would take `new` for a newer version of `old`: the same identifier, from the same developer, with nothing changed since signing.
    nonisolated static func sameDeveloper(_ new: URL, _ old: URL) -> Bool {
        var rule: SecRequirement?
        guard let o = code(old), let n = code(new), SecCodeCopyDesignatedRequirement(o, [], &rule) == errSecSuccess, let rule else { return false }
        return SecStaticCodeCheckValidity(n, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), rule) == errSecSuccess
    }

    nonisolated static func get(_ r: URLRequest) async throws -> Data {
        let quiet = URLSession(configuration: .ephemeral)
        defer { quiet.finishTasksAndInvalidate() }
        let (data, response) = try await quiet.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
    nonisolated static func save(_ url: URL) async throws -> URL {
        let quiet = URLSession(configuration: .ephemeral)
        defer { quiet.finishTasksAndInvalidate() }
        let (file, response) = try await quiet.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        // The session deletes its own file as soon as this returns.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("enma-update-\(UUID()).zip")
        try FileManager.default.moveItem(at: file, to: kept)
        return kept
    }
}
