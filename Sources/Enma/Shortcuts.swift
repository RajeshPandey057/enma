import AppKit
import EnmaCore

/// Runs the user's own shortcuts with the selected item, through the tools that come with macOS.
@MainActor enum Shortcuts {
    static func list() async -> [String] {
        (await runTool("/usr/bin/shortcuts", ["list"], timeout: 10) ?? "").split(separator: "\n").map(String.init).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    enum Input { case text(String), picture(Data), file(URL) }

    /// What the shortcut gave back, either as its output or by copying it. Nil if it failed or gave nothing.
    static func run(_ name: String, _ input: Input) async -> ClipPayload? {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("enma-\(UUID())")
        // The item is briefly on disk in plain form, so only this user may read it and it is removed at once.
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        defer { try? fm.removeItem(at: dir) }
        let from: URL, to = dir.appendingPathComponent("result")
        switch input {
        case .text(let s): from = dir.appendingPathComponent("item.txt"); guard (try? Data(s.utf8).write(to: from)) != nil else { return nil }
        case .picture(let d): from = dir.appendingPathComponent("item.png"); guard (try? d.write(to: from)) != nil else { return nil }
        case .file(let u): from = u
        }
        let before = NSPasteboard.general.changeCount
        guard await runTool("/usr/bin/shortcuts", ["run", name, "--input-path", from.path, "--output-path", to.path], timeout: 60) != nil else { return nil }
        if let d = try? Data(contentsOf: to), let p = payload(d) { return p }
        // Many shortcuts end with "Copy to Clipboard" instead.
        let pb = NSPasteboard.general
        guard pb.changeCount != before else { return nil }
        return pb.string(forType: .string).flatMap { payload(Data($0.utf8)) } ?? pb.data(forType: .png).flatMap(payload)
    }
    static func payload(_ d: Data) -> ClipPayload? {
        if let s = String(data: d, encoding: .utf8) { return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : ClipReader.text(s) }
        return NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]).map { ClipPayload(items: [[PasteType.png: $0]]) }
    }

    // MARK: Adding one

    private static let events = "com.apple.shortcuts.events"
    enum Problem: LocalizedError {
        case access, unreadable, noInput, noOutput
        var errorDescription: String? {
            switch self {
            case .access: "macOS did not let Enma check this shortcut. Allow it in System Settings, Privacy & Security, Automation."
            case .unreadable: "Not added. Shortcuts did not answer. Open the Shortcuts app once, then try again."
            case .noInput: "Not added. This shortcut takes no input. Open it in Shortcuts, and in its details turn on receiving input."
            case .noOutput: "Not added. It gave nothing back. End it with \"Stop and Output\" or \"Copy to Clipboard\"."
            }
        }
    }

    /// macOS asks the user once before it answers this.
    static func checkInput(_ name: String) async throws {
        // The question can only be asked while this small helper is running. It has no window.
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: events) {
            let quiet = NSWorkspace.OpenConfiguration()
            quiet.activates = false; quiet.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: quiet)
        }
        let answer = await runTool("/usr/bin/osascript", ["-e", """
            on run argv
                try
                    tell application id "com.apple.shortcuts.events" to return accepts input of (first shortcut whose name is (item 1 of argv))
                on error number n
                    return n
                end try
            end run
            """, name], timeout: 60)
        switch answer?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "true": return
        case "false": throw Problem.noInput
        case "-1743", nil: throw Problem.access
        default: throw Problem.unreadable
        }
    }

    /// A trial's sample and result do not belong in the history.
    private(set) static var testing = false
    private(set) static var restored = -1
    /// Runs it once for real, because nothing else tells whether it gives something back. The clipboard is left as it was.
    static func test(_ name: String, picture: Bool) async throws -> ClipPayload {
        let pb = NSPasteboard.general, count = pb.changeCount
        let saved = (pb.pasteboardItems ?? []).map { i in i.types.compactMap { t in i.data(forType: t).map { (t, $0) } } }
        testing = true
        defer {
            testing = false
            if pb.changeCount != count {
                pb.clearContents()
                pb.writeObjects(saved.map { all in let i = NSPasteboardItem(); all.forEach { i.setData($1, forType: $0) }; return i })
                restored = pb.changeCount
            }
        }
        guard let r = await run(name, picture ? .picture(samplePicture) : .text("Hello from Enma")) else { throw Problem.noOutput }
        return r
    }
    private static var samplePicture: Data {
        let image = NSImage(size: NSSize(width: 480, height: 160), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("Hello from Enma" as NSString).draw(at: NSPoint(x: 40, y: 56), withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]); return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
    }

    /// Hands Shortcuts a starter that already takes the item and gives it back. macOS shows it before adding it.
    static func makeStarter() async -> Bool { await signedStarter().map { NSWorkspace.shared.open($0) } ?? false }
    static func signedStarter() async -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("enma-shortcut")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let draft = dir.appendingPathComponent("draft.shortcut"), ready = dir.appendingPathComponent("My Enma Shortcut.shortcut")
        try? FileManager.default.removeItem(at: ready)
        guard let d = try? PropertyListSerialization.data(fromPropertyList: starter, format: .binary, options: 0), (try? d.write(to: draft)) != nil,
              await runTool("/usr/bin/shortcuts", ["sign", "--mode", "anyone", "-i", draft.path, "-o", ready.path], timeout: 30) != nil,
              FileManager.default.fileExists(atPath: ready.path) else { return nil }
        return ready
    }
    static func openEmpty() { NSWorkspace.shared.open(URL(string: "shortcuts://create-shortcut")!) }

    private static let starter: [String: Any] = [
        "WFWorkflowClientVersion": "2605.0.5", "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowImportQuestions": [Any](), "WFWorkflowTypes": [Any](), "WFWorkflowHasShortcutInputVariables": true, "WFWorkflowHasOutputFallback": false,
        "WFWorkflowIcon": ["WFWorkflowIconStartColor": 4_274_264_319, "WFWorkflowIconGlyphNumber": 59511],
        // Run by hand, it uses the clipboard.
        "WFWorkflowNoInputBehavior": ["Name": "WFWorkflowNoInputBehaviorGetClipboard", "Parameters": [String: Any]()] as [String: Any],
        "WFWorkflowInputContentItemClasses": ["WFStringContentItem", "WFRichTextContentItem", "WFURLContentItem", "WFImageContentItem", "WFPDFContentItem", "WFGenericFileContentItem"],
        "WFWorkflowOutputContentItemClasses": [Any](),
        "WFWorkflowActions": [
            ["WFWorkflowActionIdentifier": "is.workflow.actions.comment", "WFWorkflowActionParameters": ["WFCommentActionText": "Shortcut Input is the item you picked in Enma. Add your steps below, and put the result in Stop and Output. Enma pastes it."]],
            ["WFWorkflowActionIdentifier": "is.workflow.actions.output", "WFWorkflowActionParameters": ["WFOutput": ["Value": ["string": "\u{FFFC}", "attachmentsByRange": ["{0, 1}": ["Type": "ExtensionInput"]]] as [String: Any], "WFSerializationType": "WFTextTokenString"] as [String: Any]]],
        ] as [[String: Any]],
    ]
}
