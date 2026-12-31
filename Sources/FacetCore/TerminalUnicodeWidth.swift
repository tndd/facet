import Foundation

// MARK: - Unicode Display Width (ASCII fast-path + East Asian Wide / Emoji / Combining)

public enum TerminalUnicodeWidth {
    /// Returns `true` for non-control combining marks, macOS NFD voiced sound marks, variation selectors, ZWJ, and emoji skin-tone modifiers.
    public static func isCombiningOrZeroWidth(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v < 0x80 { return false }
        return (0x0300...0x036F).contains(v)
            || (0x1AB0...0x1AFF).contains(v)
            || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v)
            || v == 0x3099 || v == 0x309A // macOS NFD combining dakuten / handakuten
            || (0xFE00...0xFE0F).contains(v)
            || (0xFE20...0xFE2F).contains(v)
            || (0xE0100...0xE01EF).contains(v)
            || (0x1F3FB...0x1F3FF).contains(v) // Emoji Fitzpatrick skin-tone modifiers
            || v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF
    }

    /// Combines a trailing scalar onto an existing grapheme cluster when valid.
    public static func combine(_ scalar: UnicodeScalar, onto base: Character) -> Character {
        var combined = String(base)
        combined.unicodeScalars.append(scalar)
        if combined.count == 1, let first = combined.first {
            return first
        }
        return base
    }

    public static func displayWidth(of scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        if v < 0x20 || v == 0x7F { return 0 }
        if v < 0x7F { return 1 }

        if isCombiningOrZeroWidth(scalar) {
            return 0
        }

        // East Asian Wide & Fullwidth ranges (CJK, Kana, Hangul, Fullwidth punctuation, Emoji)
        if (0x1100...0x115F).contains(v)
            || (0x2329...0x232A).contains(v)
            || (0x2E80...0x303E).contains(v)
            || (0x3040...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0xA4CF).contains(v)
            || (0xA960...0xA97F).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v) {
            return 2
        }

        return 1
    }
}
