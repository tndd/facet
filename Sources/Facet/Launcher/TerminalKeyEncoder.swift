import AppKit

/// キー入力を、端末のプログラムへ送る VT100/xterm の制御列に変換する。
enum TerminalKeyEncoder {
    static func controlByte(for event: NSEvent) -> UInt8? {
        guard let raw = event.charactersIgnoringModifiers, let first = raw.unicodeScalars.first else {
            return nil
        }
        let v = first.value
        if v == 0x20 { return 0x00 } // Ctrl+Space
        if v >= 0x61 && v <= 0x7A { return UInt8(v - 0x60) } // a..z -> 1..26
        if v >= 0x41 && v <= 0x5A { return UInt8(v - 0x40) } // A..Z -> 1..26
        switch v {
        case 0x5B: return 0x1B // Ctrl+[
        case 0x5C: return 0x1C // Ctrl+\
        case 0x5D: return 0x1D // Ctrl+]
        case 0x5E, 0x36: return 0x1E // Ctrl+^
        case 0x5F, 0x2D: return 0x1F // Ctrl+_
        default: return nil
        }
    }

    static func specialKeySequence(for event: NSEvent, applicationCursorKeys: Bool) -> String? {
        let mods = event.modifierFlags.intersection([.shift, .option, .control])
        let xtermMod = xtermModifierParameter(mods)

        switch event.keyCode {
        case 53: return "\u{1B}"                 // Escape
        case 36, 76: return "\r"                 // Return / Keypad Enter
        case 51: return "\u{7F}"                 // Backspace
        case 48: return mods == .shift ? "\u{1B}[Z" : "\t" // Tab / Shift+Tab
        case 117: return xtermMod > 1 ? "\u{1B}[3;\(xtermMod)~" : "\u{1B}[3~" // Forward Delete
        case 126: // Up
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)A" }
            return applicationCursorKeys ? "\u{1B}OA" : "\u{1B}[A"
        case 125: // Down
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)B" }
            return applicationCursorKeys ? "\u{1B}OB" : "\u{1B}[B"
        case 124: // Right
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)C" }
            return applicationCursorKeys ? "\u{1B}OC" : "\u{1B}[C"
        case 123: // Left
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)D" }
            return applicationCursorKeys ? "\u{1B}OD" : "\u{1B}[D"
        case 115: return xtermMod > 1 ? "\u{1B}[1;\(xtermMod)H" : "\u{1B}[H" // Home
        case 119: return xtermMod > 1 ? "\u{1B}[1;\(xtermMod)F" : "\u{1B}[F" // End
        case 116: return xtermMod > 1 ? "\u{1B}[5;\(xtermMod)~" : "\u{1B}[5~" // Page Up
        case 121: return xtermMod > 1 ? "\u{1B}[6;\(xtermMod)~" : "\u{1B}[6~" // Page Down
        case 122: return "\u{1B}OP"   // F1
        case 120: return "\u{1B}OQ"   // F2
        case 99:  return "\u{1B}OR"   // F3
        case 118: return "\u{1B}OS"   // F4
        case 96:  return "\u{1B}[15~" // F5
        case 97:  return "\u{1B}[17~" // F6
        case 98:  return "\u{1B}[18~" // F7
        case 100: return "\u{1B}[19~" // F8
        case 101: return "\u{1B}[20~" // F9
        case 109: return "\u{1B}[21~" // F10
        case 103: return "\u{1B}[23~" // F11
        case 111: return "\u{1B}[24~" // F12
        default:
            return nil
        }
    }

    private static func xtermModifierParameter(_ mods: NSEvent.ModifierFlags) -> Int {
        var code = 1
        if mods.contains(.shift) { code += 1 }
        if mods.contains(.option) { code += 2 }
        if mods.contains(.control) { code += 4 }
        return code
    }
}
