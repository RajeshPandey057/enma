import EnmaCore
import SwiftUI
import UniformTypeIdentifiers

extension ClipKind {
    var label: String { self == .pdf ? "PDF" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .file: "folder"
        }
    }
    var tint: Color {
        switch self {
        case .text: Ink.dim
        case .code: Ink.green
        case .link: Ink.blue
        case .color: Ink.magenta
        case .image: Ink.orange
        case .pdf: Ink.red
        case .file: Ink.cyan
        }
    }
}

/// The current theme's colours. Catppuccin unless another is chosen, so the ring sits well next to a terminal.
enum Ink {
    static var ground: Color { color(\.ground) }
    static var text: Color { color(\.text) }
    static var soft: Color { color(\.soft) }
    static var dim: Color { color(\.dim) }
    static var accent: Color { Look.color(Look.now.accent) ?? blue }
    static var blue: Color { color(\.blue) }
    static var green: Color { color(\.green) }
    static var cyan: Color { color(\.cyan) }
    static var red: Color { color(\.red) }
    static var orange: Color { color(\.orange) }
    static var magenta: Color { color(\.magenta) }

    static func make(_ v: Int) -> NSColor {
        NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
    }
    private static func color(_ part: KeyPath<Palette, Int>) -> Color {
        pair(dark: Look.now.palettes.dark[keyPath: part], light: Look.now.palettes.light[keyPath: part])
    }
    static func pair(dark: Int, light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { make($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) })
    }

    static func nsMono(_ size: CGFloat, bold: Bool = false) -> NSFont {
        let family = Look.now.fontFamily.isEmpty ? standardFamily : Look.now.fontFamily
        return family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size) }
            ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static let standardFamily = ["Maple Mono NF CN", "Maple Mono NF", "Maple Mono", "FiraCode Nerd Font"]
        .first { NSFontManager.shared.availableMembers(ofFontFamily: $0) != nil }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let chosen = Look.now.fontFamily, size = size * Look.now.scale
        return (chosen.isEmpty ? standardFamily : chosen as String?).map { Font.custom($0, fixedSize: size).weight(weight) } ?? .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Liquid Glass where available, the older blur elsewhere, and solid when transparency is turned off.
struct GlassGround: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    func body(content: Content) -> some View {
        let look = Look.now, tint = Ink.ground.opacity(look.opacity)
        if solid || look.opacity >= 1 {
            content.background(Ink.ground, in: shape).overlay(shape.strokeBorder(Ink.dim.opacity(0.4)))
        } else if look.blur == .none {
            content.background(tint, in: shape).overlay(shape.strokeBorder(Ink.text.opacity(0.16)))
        } else if #available(macOS 26.0, *), look.blur != .blur {
            content.glassEffect((look.blur == .clear ? Glass.clear : .regular).tint(tint), in: shape)
        } else {
            content.background(tint).background(Blur()).clipShape(shape).overlay(shape.strokeBorder(Ink.text.opacity(0.12)))
        }
    }
}

private struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Holds the ring in a clear window that never changes size, so the glass itself can grow and shrink smoothly.
struct RingStage: View {
    @ObservedObject var model: RingModel
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let frame = model.frame
        RingView(model: model)
            // Settings can change between openings, and views with unchanged input would keep the old look.
            .id(Look.now)
            .frame(width: frame.width, height: frame.height)
            .scaleEffect(model.shown || still ? 1 : 0.96, anchor: .top)
            .animation(still ? nil : .spring(response: 0.26, dampingFraction: 0.84), value: frame)
            .animation(still ? nil : .spring(response: 0.18, dampingFraction: 0.8), value: model.shown)
            // Not faded in: half-transparent text over a busy window is unreadable, and the ring must be readable at once.
            .opacity(model.shown ? 1 : 0)
            .offset(x: frame.minX, y: frame.minY)
            .animation(still ? nil : .spring(response: 0.26, dampingFraction: 0.84), value: frame)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct RingView: View {
    @ObservedObject var model: RingModel
    @Environment(\.accessibilityReduceMotion) private var still
    /// Short enough to keep up with fast tapping.
    private var glide: Animation? { still ? nil : .spring(response: 0.16, dampingFraction: 0.86) }
    static let highlight = RoundedRectangle(cornerRadius: 10, style: .continuous)

    static var rowHeight: CGFloat { (30 * Look.now.scale).rounded() }

    /// The small view is only as tall as its rows. The large one adds a preview beside the list.
    static func size(enlarged: Bool, count: Int, in area: CGSize) -> CGSize {
        let most = Look.now.rows, chrome: CGFloat = 38 + 10 + (enlarged || Look.now.hints ? 38 : 0)
        let rows = min(enlarged ? max(12, most) : max(1, min(count, most)), Int((area.height - 40 - chrome) / rowHeight))
        return CGSize(width: min((enlarged ? 860 : 440) * Look.now.scale, area.width - 40), height: chrome + CGFloat(rows) * rowHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.peek { PeekView(model: model).transition(.opacity) } else { full.transition(.opacity) }
        }
        .font(Ink.mono(12))
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // New content is laid out at its final place at once. Clipping lets the growing glass uncover it.
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(GlassGround())
    }

    private var full: some View {
        VStack(spacing: 0) {
            prompt
            HStack(spacing: 0) {
                list.frame(width: model.wide ? 300 * Look.now.scale : nil)
                if model.pane != .list { options.transition(.opacity) } else if model.enlarged { stage.transition(.opacity) }
            }
            .frame(maxHeight: .infinity)
            if model.wide || Look.now.hints { footer }
        }
    }

    private var prompt: some View {
        HStack(spacing: 8) {
            Text("❯").foregroundStyle(Ink.accent)
            if let query = model.query {
                HStack(spacing: 1) {
                    Text(query)
                    Rectangle().fill(Ink.accent).frame(width: 7, height: 14)
                    if query.isEmpty { Text(" search, tab for type").foregroundStyle(Ink.dim) }
                }
            } else if let item = model.selected {
                Text(item.sensitive ? "hidden" : item.kind.rawValue).foregroundStyle(item.sensitive ? Ink.orange : item.kind.tint)
                if let source = item.sourceName { Text(source.lowercased()).foregroundStyle(Ink.dim) }
                Text(item.createdAt, format: .relative(presentation: .numeric, unitsStyle: .narrow)).foregroundStyle(Ink.dim)
                if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Ink.accent) }
            } else {
                Text("clipboard")
            }
            Spacer()
            if model.notice == nil, model.fitted, let fit = model.fit { Text("→ \(fit)").foregroundStyle(Ink.green) }
            if model.notice == nil, model.hidingKeys, let s = model.secret { Text("\(s) left out").foregroundStyle(Ink.green) }
            if let notice = model.notice { Text(notice).foregroundStyle(Ink.orange) }
            if !model.marks.order.isEmpty { Text("\(model.marks.order.count) marked").foregroundStyle(Ink.accent) }
            if !model.cards.isEmpty {
                Text("\(model.index + 1)/\(model.cards.count)").foregroundStyle(Ink.dim)
                    .contentTransition(.numericText(value: Double(model.index))).animation(glide, value: model.index)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    private var stage: some View {
        VStack(alignment: .leading, spacing: 8) {
            PreviewStage(preview: model.preview)
            FactLine(facts: model.facts)
        }
            .padding(.leading, 14).padding(.trailing, 16).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .overlay(alignment: .leading) { Ink.text.opacity(0.12).frame(width: 1).padding(.vertical, 6) }
    }

    @ViewBuilder private var list: some View {
        if model.cards.isEmpty {
            Text(model.query == nil ? "Nothing copied yet" : "No matches").foregroundStyle(Ink.dim)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        let words = Query(model.query ?? "").words
                        ForEach(Array(model.cards.enumerated()), id: \.element.id) { i, item in
                            Row(item: item, selected: i == model.index, mark: model.marks.position(item.id), words: words)
                                .id(item.id)
                                .onTapGesture { model.onPick(i) }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(item.sensitive ? "Hidden item" : "\(item.kind.label), \(item.title)")
                                .accessibilityAddTraits(i == model.index ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .background(alignment: .top) { marker(model.index) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
                .onAppear { scroll(proxy) }
                .onChange(of: model.selected?.id) { scroll(proxy) }
                .onChange(of: model.enlarged) { scroll(proxy) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if let id = model.selected?.id { withAnimation(glide) { proxy.scrollTo(id) } }
    }

    /// One highlight that slides, instead of one per row that blinks on and off.
    private func marker(_ i: Int) -> some View {
        Self.highlight.fill(Ink.accent.opacity(0.36))
            .overlay(Self.highlight.strokeBorder(Ink.accent.opacity(0.35), lineWidth: 0.5))
            .frame(height: Self.rowHeight)
            .offset(y: CGFloat(i) * Self.rowHeight)
            .animation(glide, value: i)
    }

    private var options: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    if model.options.isEmpty { Text(emptyPane).foregroundStyle(Ink.dim).padding(8).fixedSize(horizontal: false, vertical: true) }
                    ForEach(Array(model.options.enumerated()), id: \.offset) { i, o in
                        HStack(spacing: 10) {
                            Image(systemName: o.symbol(in: model.pane)).font(.system(size: 11)).frame(width: 16)
                                .foregroundStyle(i == model.option ? Ink.accent : Ink.dim)
                            Text(o.title).foregroundStyle(i == model.option ? Ink.text : Ink.soft).frame(width: 164 * Look.now.scale, alignment: .leading)
                            Text(o.preview.replacingOccurrences(of: "\n", with: " ⏎ ")).foregroundStyle(i == model.option ? Ink.text : Ink.dim)
                            Spacer(minLength: 0)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { model.onOption(i) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(i == model.option ? [.isButton, .isSelected] : .isButton)
                        .id(i)
                    }
                }
                .background(alignment: .top) { if !model.options.isEmpty { marker(model.option) } }
            }
            .onChange(of: model.option) { _, i in withAnimation(glide) { proxy.scrollTo(i) } }
            .onChange(of: model.pane) { proxy.scrollTo(0) }
        }
        .padding(.leading, 8).padding(.trailing, 8).padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) { Ink.text.opacity(0.12).frame(width: 1).padding(.vertical, 6) }
    }

    private var emptyPane: String {
        switch model.pane {
        case .snippets: "No snippets yet. Add one in Settings, or press x on any text."
        case .details: "No details for this"
        case .ai: "Nothing to read here"
        default: "No actions for this"
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            // As many as fit, the most useful first.
            ViewThatFits(in: .horizontal) {
                ForEach((1...max(1, hints.count)).reversed(), id: \.self) { n in
                    HStack(spacing: 10) { ForEach(hints.prefix(n), id: \.0) { h in KeyHint(h.0, h.1, warning: h.0 == "u") } }.fixedSize()
                }
            }
            Spacer(minLength: 0)
            if model.pane == .list, model.query == nil { KeyHint("?", "keys").fixedSize() }
            if model.pane == .list { OpenBar(targets: model.targets) { model.onOpen($0) } }
        }
        .font(Ink.mono(11)).lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 30)
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    private var hints: [(String, String)] {
        if model.query != nil { return [("tab", "type"), ("↩", "paste"), ("esc", "back")] }
        switch model.pane {
        case .tools: return [("x", "next"), ("\(KeyCombo.open.modifiers) up", "paste"), (KeyCombo.open.name, "back to the list")]
        case .details: return [("d", "next"), ("\(KeyCombo.open.modifiers) up", "paste"), (KeyCombo.open.name, "back to the list")]
        case .snippets: return [("s", "next"), ("\(KeyCombo.open.modifiers) up", "paste"), (KeyCombo.open.name, "back to the list")]
        case .keys: return [("?", "next"), (KeyCombo.open.name, "back to the list")]
        case .list:
            // What this item allows comes first, so tools are met when they are useful.
            var out: [(String, String)] = []
            if let s = model.secret { out.append(("u", model.hidingKeys ? "keep the \(s)" : "leave it out")) }
            if let f = model.fit { out.append(("tab", model.fitted ? "as copied" : f)) }
            if model.links > 1 { out.append(("w", "open \(model.links) links")) }
            if model.pieces > 1 { out.append(("r", "\(model.pieces) items, one by one")) }
            if let r = model.readable { out.append(("d", r)) }
            if model.marks.order.count > 1 { out += [("x", "combine"), ("r", "one by one"), ("e", "by example")] }
            else { out += [("x", "tools")] + (model.lastTool.map { [(".", $0.lowercased())] } ?? []) + [("space", model.enlarged ? "close preview" : "preview"), ("d", "details"), ("a", "ai"), ("n", "note")].filter { $0.0 != "d" || model.readable == nil } }
            return out
        case .ai: return [("a", "next"), ("\(KeyCombo.open.modifiers) up", "start"), (KeyCombo.open.name, "back to the list")]
        }
    }
}

struct Row: View {
    let item: ClipItem
    let selected: Bool
    let mark: Int?
    let words: [String]

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 18, height: 18)
            let label = RowLabel.make(item, selected: selected, words: words)
            label.main.lineLimit(1).truncationMode(item.kind == .file ? .middle : .tail).layoutPriority(1)
            if let rest = label.rest { rest.lineLimit(1).truncationMode(item.kind == .file ? .head : .tail) }
            Spacer(minLength: 0)
            if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Ink.accent) }
            if Look.now.appIcons, let app = AppIcons.icon(item.sourceBundleID) {
                Image(nsImage: app).resizable().frame(width: 16, height: 16).opacity(selected ? 1 : 0.7)
            }
        }
        .font(Ink.mono(12))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: RingView.rowHeight, maxHeight: RingView.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// From the name alone, so drawing the list never reads the disk.
    private var fileSymbol: String {
        guard item.filePaths.count == 1, let path = item.filePaths.first else { return "doc.on.doc" }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext.isEmpty { return "folder" }
        if ext == "ts" { return "chevron.left.forwardslash.chevron.right" }
        guard let type = UTType(filenameExtension: ext) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .json) || type.conforms(to: .script) { return "chevron.left.forwardslash.chevron.right" }
        return type.conforms(to: .text) ? "doc.text" : "doc"
    }

    @ViewBuilder private var icon: some View {
        if let mark {
            Text("\(mark)").font(Ink.mono(10, .bold)).foregroundStyle(Ink.ground)
                .frame(width: 18, height: 18).background(Ink.accent, in: Circle())
        } else if !item.sensitive, item.kind == .image, let image = Thumbnails.image(item) {
            Image(nsImage: image).resizable().scaledToFill().frame(width: 18, height: 18).clipShape(RoundedRectangle(cornerRadius: 3))
        } else if !item.sensitive, item.kind == .color, let color = Color(clip: item.title) {
            RoundedRectangle(cornerRadius: 3).fill(color)
        } else {
            Image(systemName: item.sensitive ? "eye.slash" : item.kind == .file ? fileSymbol : item.kind.symbol)
                .font(.system(size: 11)).foregroundStyle(item.sensitive ? Ink.orange : item.kind.tint)
        }
    }
}
