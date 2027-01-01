import AppKit
import EnmaCore
import Carbon.HIToolbox

/// Types text one key at a time, for fields that refuse a paste.
@MainActor enum Typist {
    static let most = 2000
    private typealias Stroke = (code: CGKeyCode, flags: CGEventFlags)

    /// Real key codes where the layout has the character, because remote desktops send those on and ignore the text beside them.
    private static func layout() -> [String: Stroke] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let keys = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return [:] }
            var out: [String: Stroke] = [:]
            // Plain keys first, so a character on two keys uses the simpler one. The numeric keypad starts at 65.
            for (modifiers, flags) in [(0, []), (shiftKey, .maskShift), (optionKey, .maskAlternate), (shiftKey | optionKey, [.maskShift, .maskAlternate])] as [(Int, CGEventFlags)] {
                for code in 0..<UInt16(51) where code != 36 && code != 48 {
                    var dead: UInt32 = 0, length = 0, chars = [UniChar](repeating: 0, count: 4)
                    guard UCKeyTranslate(keys, code, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, UInt32(LMGetKbdType()), 0, &dead, 4, &length, &chars) == noErr, length > 0, dead == 0 else { continue }
                    let s = String(utf16CodeUnits: chars, count: length)
                    if out[s] == nil { out[s] = (CGKeyCode(code), flags) }
                }
            }
            return out
        }
    }

    /// False if the user switched to another app part-way.
    static func type(_ s: String, into target: pid_t?) async -> Bool {
        let keys = layout(), source = CGEventSource(stateID: .privateState)
        // The app needs a moment to notice that ⌥ was released.
        try? await Task.sleep(for: .milliseconds(80))
        for c in s.replacingOccurrences(of: "\r\n", with: "\n") {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return false }
            var known: Stroke? = c == "\n" ? (36, []) : c == "\t" ? (48, []) : keys[String(c)]
            // Sent as a plain character, or macOS would take it for the key that opens the list.
            if let k = known, KeyCombo.open.matches(Int64(k.code), k.flags) { known = nil }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: known?.code ?? 0, keyDown: down)
                e?.flags = known?.flags ?? []
                if known == nil { let u = Array(String(c).utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
                // Past session taps, like a paste, so the list's own keys do not react to it.
                e?.post(tap: .cgAnnotatedSessionEventTap)
            }
            try? await Task.sleep(for: .milliseconds(6))
        }
        return true
    }
}
