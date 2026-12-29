import AppKit
import EnmaCore
import SwiftUI

/// Everything about appearance that the user can change.
struct Look: Hashable {
    enum Blur: String, CaseIterable { case glass, clear, blur, none }
    enum Position: String, CaseIterable { case center, pointer }
    enum Opening: String, CaseIterable { case list, peek }

    /// "system", "dark", "light", "ghostty", a theme name, or "dark:one,light:two".
    var theme = Themes.standard.name
    var accent = "blue"
    var opacity = 0.75
    var blur = Blur.clear
    var fontFamily = ""
    var fontSize = 12.0
    var rows = 8
    var position = Position.center
    var opening = Opening.peek
    var appIcons = true
    var hints = true
    /// Worked out from the theme, not saved.
    var palettes = Palettes(Themes.standard)

    /// Set by Preferences. Colours and fonts read it while drawing.
    static var now = Look()
    /// Strong colours of our own, for dark and for light grounds. Taken from the theme they were as faint as its text.
    static let accents: [(name: String, dark: Int, light: Int)] = [
        ("blue", 0x3D8BFF, 0x0B5CFF), ("cyan", 0x00D5F5, 0x007A99), ("green", 0x1FE05A, 0x0A7D33), ("lime", 0xB6F500, 0x4B7A00),
        ("amber", 0xFFC400, 0x946200), ("orange", 0xFF5A1F, 0xD13800), ("red", 0xFF3B5C, 0xD4002F), ("pink", 0xFF4FA3, 0xC4006A)]

    var scale: CGFloat { fontSize / 12 }
    var appearance: NSAppearance? { palettes.appearance }

    static func color(_ accent: String) -> Color? {
        // An older name for it.
        let name = accent == "magenta" ? "pink" : accent
        guard let a = accents.first(where: { $0.name == name }) else { return Color(clip: accent) }
        return Ink.pair(dark: now.palettes.dark.accent(a.dark, a.light), light: now.palettes.light.accent(a.dark, a.light))
    }
}

extension Palettes {
    /// Nil follows macOS.
    var appearance: NSAppearance? { isDark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) } }
}

/// Where the glass sits inside the clear window that covers the screen. Origin is the top left.
enum RingLayout {
    static func frame(peek: Bool, enlarged: Bool, count: Int, area: CGSize, pointer: CGPoint?) -> CGRect {
        let size = peek ? PeekView.size : RingView.size(enlarged: enlarged, count: count, in: area)
        guard let pointer else {
            // The top edge stays put while the list grows and shrinks under it.
            let top = (area.height - RingView.size(enlarged: true, count: 0, in: area).height) / 2
            return CGRect(x: (area.width - size.width) / 2, y: max(0, top), width: size.width, height: size.height)
        }
        let edge: CGFloat = 12
        return CGRect(x: max(edge, min(pointer.x + 14, area.width - size.width - edge)),
                      y: max(edge, min(pointer.y + 20, area.height - size.height - edge)), width: size.width, height: size.height)
    }
}

/// The compact first view: a wheel with the selected item in the middle and its neighbours turning past it.
struct PeekView: View {
    @ObservedObject var model: RingModel
    @Environment(\.accessibilityReduceMotion) private var still
    static var step: CGFloat { 36 * Look.now.scale }
    static var size: CGSize { CGSize(width: 360 * Look.now.scale, height: step * 3 + 12) }

    var body: some View {
        ZStack {
            RingView.highlight.fill(Ink.accent.opacity(0.36))
                .overlay(RingView.highlight.strokeBorder(Ink.accent.opacity(0.35), lineWidth: 0.5))
                .frame(height: Self.step).padding(.horizontal, 8)
            ForEach(slots, id: \.item.id) { slot in
                Row(item: slot.item, selected: slot.offset == 0, mark: nil, words: [])
                    .padding(.horizontal, 8)
                    .scaleEffect(1 - 0.08 * abs(Double(slot.offset)))
                    .rotation3DEffect(.degrees(still ? 0 : Double(slot.offset) * -28), axis: (1, 0, 0), perspective: 0.4)
                    .opacity(slot.offset == 0 ? 1 : abs(slot.offset) == 1 ? 0.5 : 0)
                    .offset(y: CGFloat(slot.offset) * Self.step)
                    .onTapGesture { model.onPick(slot.index) }
            }
            if model.cards.isEmpty { Text("Nothing copied yet").foregroundStyle(Ink.dim) }
        }
        .animation(still ? nil : .spring(response: 0.2, dampingFraction: 0.86), value: model.index)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if model.cards.count > 1 { Text("\(model.index + 1)/\(model.cards.count)").font(Ink.mono(10)).foregroundStyle(Ink.dim).padding(.trailing, 14).padding(.bottom, 6) }
        }
    }

    /// Two either side, so a row can fade in as it turns into view. Fewer when the same item would appear twice.
    private var slots: [(offset: Int, index: Int, item: ClipItem)] {
        let n = model.cards.count
        guard n > 0 else { return [] }
        let below = min(2, n / 2), above = min(2, (n - 1) / 2)
        return (-above...below).map { o in
            let i = ((model.index + o) % n + n) % n
            return (o, i, model.cards[i])
        }
    }
}
