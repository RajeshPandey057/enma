import AppKit
import EnmaCore
import SwiftUI

/// Pastes several items, or the pieces of one, each where the user double-clicks or presses ⌥V. For filling in forms.
@MainActor final class CursorQueue: ObservableObject {
    enum Step { case item(ClipItem), part(Part) }
    @Published private(set) var steps: [Step] = [] { didSet { changed() } }
    @Published private(set) var index = 0
    private let paster: Paster
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var idle: Timer?
    /// The item the pieces came from, once one of them has replaced it on the clipboard.
    private var whole: ClipItem?, replaced = false

    var isActive: Bool { index < steps.count }
    var current: Step? { isActive ? steps[index] : nil }

    var say: (String) -> Void = { _ in }
    /// It started or ended.
    var changed: () -> Void = {}
    init(paster: Paster) { self.paster = paster }

    func start(_ items: [ClipItem]) { begin(items.map(Step.item)) }
    func start(_ parts: [Part], of item: ClipItem) {
        begin(parts.map(Step.part))
        whole = item
    }

    private func begin(_ new: [Step]) {
        cancel()
        guard !new.isEmpty else { return }
        steps = new
        index = 0
        let p = panel ?? makePanel()
        panel = p
        p.appearance = Look.now.appearance
        p.setContentSize(QueueView.panel)
        follow()
        p.orderFrontRegardless()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } },
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] e in
                guard e.clickCount == 2 else { return }
                // The app needs a moment to put its cursor where the click was.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { MainActor.assumeIsolated { self?.next() } }
            },
        ].compactMap { $0 }
        rest()
    }

    func next() {
        switch current {
        case .item(let item): if let left = paster.paste([item]).first { say("\(left) left out") }
        case .part(let part): paster.paste(part: part); replaced = true
        case nil: return
        }
        skip()
    }

    /// For a field that is not in the form, or is a menu.
    func skip() {
        guard isActive else { return }
        index += 1
        if isActive { rest() } else { cancel() }
    }

    func back() {
        guard isActive else { return }
        index = max(0, index - 1)
        rest()
    }

    func cancel() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        idle?.invalidate()
        panel?.orderOut(nil)
        steps = []
        index = 0
        guard let item = whole else { return }
        whole = nil
        guard replaced else { return }
        replaced = false
        // The form reads the last piece a moment after the paste.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            if let self, !self.isActive { self.paster.putBack(item) }
        }
    }

    /// A forgotten queue would paste on some later double-click.
    private func rest() {
        idle?.invalidate()
        idle = .scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
    }

    private func follow() {
        guard let panel else { return }
        let m = NSEvent.mouseLocation, area = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: min(m.x + 18, area.maxX - panel.frame.width), y: max(m.y - panel.frame.height - 14, area.minY)))
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: QueueView.panel), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.sharingType = Capture.sharing
        let host = NSHostingView(rootView: QueueView(queue: self))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}

struct QueueView: View {
    /// Room for the keys at any text size.
    static var panel: CGSize { CGSize(width: 380 * Look.now.scale + 8, height: 68 * Look.now.scale + 8) }
    @ObservedObject var queue: CursorQueue
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch queue.current {
                case .item(let item): Row(item: item, selected: true, mark: queue.index + 1, words: [])
                case .part(let part): PartRow(part: part)
                case nil: EmptyView()
                }
            }
            .id(queue.index).transition(.push(from: .bottom))
            HStack(spacing: 8) {
                KeyHint("2× click", "paste")
                KeyHint("⌥s", "skip")
                KeyHint("⌥z", "back")
                KeyHint("esc", "stop")
                Spacer(minLength: 0)
                Text("\(queue.index + 1)/\(max(queue.steps.count, 1))").foregroundStyle(Ink.dim)
            }
            .padding(.horizontal, 8)
        }
        .font(Ink.mono(11))
        .padding(8)
        .frame(width: 380 * Look.now.scale, height: 68 * Look.now.scale)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: queue.index)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(GlassGround())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The name of the field next to what goes in it.
struct PartRow: View {
    let part: Part
    var body: some View {
        HStack(spacing: 9) {
            Text(part.name.lowercased()).foregroundStyle(Ink.accent).layoutPriority(1)
            Text(part.hidden ? "••••••" : part.value).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(Ink.mono(12)).lineLimit(1)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: RingView.rowHeight, maxHeight: RingView.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
