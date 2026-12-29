import AVKit
import PDFKit
import EnmaCore
import SwiftUI

struct PreviewStage: View {
    let preview: Preview
    /// The ring never has the keyboard, so text selected there could not be copied.
    var selectable = false

    var body: some View { content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }

    @ViewBuilder private var content: some View {
        switch preview {
        case .none: ProgressView().controlSize(.small)
        case .missing: Text("This file was moved or deleted.").foregroundStyle(Ink.dim)
        case .masked:
            Text("Looks like a password or code.\nDeleted after an hour unless pinned.").foregroundStyle(Ink.dim).lineSpacing(4)
        case .text(let s): scroll(Text(s))
        case .code(let s): scroll(Text(s))
        case .link(let s):
            VStack(alignment: .leading, spacing: 5) {
                Text(URLComponents(string: s)?.host ?? s).font(Ink.mono(15, .semibold))
                Text(s).foregroundStyle(Ink.dim).lineLimit(12)
            }
        case .color(let s):
            VStack(alignment: .leading, spacing: 12) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(clip: s) ?? .clear)
                Text(s.uppercased()).font(Ink.mono(18, .semibold))
            }
        case .image(let image): rounded(Image(nsImage: image).resizable().scaledToFit())
        case .pdf(let doc): rounded(PDFPane(document: doc))
        case .video(let url): rounded(VideoPane(url: url))
        case .folder(let entries, let total):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if entries.isEmpty { Text("Empty folder").foregroundStyle(Ink.dim) }
                    ForEach(entries, id: \.name) { e in
                        HStack(spacing: 8) {
                            Image(systemName: e.isFolder ? "folder.fill" : "doc").font(.system(size: 11)).frame(width: 16)
                                .foregroundStyle(e.isFolder ? Ink.accent : Ink.dim)
                            Text(e.name).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    if total > entries.count { Text("+ \(total - entries.count) more").foregroundStyle(Ink.dim) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .other(let path, let image):
            VStack(alignment: .leading, spacing: 10) {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                Text((path as NSString).lastPathComponent).lineLimit(2)
            }
        }
    }

    private func scroll(_ text: Text) -> some View {
        ScrollView {
            let text = text.font(Ink.mono(12)).lineSpacing(3)
            Group { if selectable { text.textSelection(.enabled) } else { text } }.frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
    private func rounded(_ v: some View) -> some View { v.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
}

private struct PDFPane: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}

private struct VideoPane: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        guard (v.player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
        v.player?.pause()
        let player = AVPlayer(url: url)
        // A preview should not start making noise. The controls can turn sound on.
        player.isMuted = true
        v.player = player
        player.play()
    }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause(); v.player = nil }
}

/// A preview that stays on screen after the ring closes.
struct ReferenceView: View {
    let item: ClipItem
    let preview: Preview
    var files: @MainActor () -> [URL] = { [] }
    /// Text can be selected and dragged by itself. A picture is dragged as a whole, and the rest by the label, because it can scroll or play.
    private var canDrag: Bool { [.image, .pdf, .file].contains(item.kind) }
    private var isPicture: Bool { if case .image = preview { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.kind == .file ? (item.filePaths.first ?? "" as String).abbreviated : item.title)
                .lineLimit(1).truncationMode(.head).foregroundStyle(Ink.dim)
                .padding(.leading, 76).padding(.trailing, 14).frame(height: 30)
            PreviewStage(preview: preview, selectable: true)
                .overlay { if isPicture { DragOut(item: item, files: files) } }
                .padding(.horizontal, 14).padding(.bottom, 8)
            HStack(spacing: 6) {
                OpenBar(targets: OpenTarget.all(for: item), hint: false) { $0.open(item) }
                Spacer(minLength: 0)
                if canDrag {
                    HStack(spacing: 5) { Image(systemName: "hand.draw"); Text("drag out") }
                        .font(Ink.mono(11)).foregroundStyle(Ink.dim)
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(Ink.text.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay { DragOut(item: item, files: files) }
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
        }
        .font(Ink.mono(12))
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(GlassGround())
        .ignoresSafeArea()
    }
}

struct OpenBar: View {
    let targets: [OpenTarget]
    var hint = true
    let open: (OpenTarget) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(targets.enumerated()), id: \.element.id) { i, t in
                Button { open(t) } label: {
                    HStack(spacing: 5) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: t.app.path)).resizable().frame(width: 15, height: 15)
                        Text(i == 0 ? "\(hint ? "o  " : "")Open in \(t.name)" : t.name)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Ink.text.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(Ink.mono(11)).lineLimit(1)
    }
}

extension Color {
    init?(clip s: String) {
        guard let c = Classifier.rgb(from: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }
}
extension String { var abbreviated: String { (self as NSString).abbreviatingWithTildeInPath } }
