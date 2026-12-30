import CoreGraphics
import FacetCore

/// Pure hotkey & custom key-binding matcher shared between `keyDown` and `keyUp` paths.
enum HotkeyRouter {
    enum Match {
        case launcher
        case clipboard
        case rule(KeyBindingRule)
    }

    private static let relevantModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    static func isPotentialCopy(event: CGEvent, launcher: LauncherConfig) -> Bool {
        guard launcher.enabled && launcher.clipboardEnabled else { return false }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = event.flags.intersection(relevantModifiers)
        return mods == .maskCommand && (code == 8 || code == 7) // Cmd+C / Cmd+X
    }

    static func match(
        event: CGEvent,
        launcher: LauncherConfig,
        keyBindings: [KeyBindingRule],
        hardwareHandledKeyCodes: Set<UInt16>
    ) -> Match? {
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = event.flags.intersection(relevantModifiers)

        if launcher.enabled {
            if matchesLauncherHotkey(code: code, mods: mods, hotkey: launcher.hotkey) {
                return .launcher
            }
            if launcher.clipboardEnabled,
               matchesClipboardHotkey(code: code, mods: mods, hotkey: launcher.clipboardHotkey) {
                return .clipboard
            }
        }

        guard mods.isEmpty, !hardwareHandledKeyCodes.contains(code) else { return nil }
        if let rule = keyBindings.first(where: { $0.enabled && $0.keyCode == code }) {
            return .rule(rule)
        }
        return nil
    }

    static func allowsKeyRepeat(for action: CuratedAction) -> Bool {
        switch action {
        case .keyboardBacklightDown, .keyboardBacklightUp,
             .displayBrightnessDown, .displayBrightnessUp,
             .volumeDown, .volumeUp:
            return true
        default:
            return false
        }
    }

    private static func matchesLauncherHotkey(code: UInt16, mods: CGEventFlags, hotkey: LauncherHotkey) -> Bool {
        guard code == hotkey.keyCode else { return false }
        switch hotkey {
        case .optionSpace:  return mods == .maskAlternate
        case .commandSpace: return mods == .maskCommand
        case .controlSpace: return mods == .maskControl
        }
    }

    private static func matchesClipboardHotkey(code: UInt16, mods: CGEventFlags, hotkey: ClipboardHotkey) -> Bool {
        guard code == hotkey.keyCode else { return false }
        switch hotkey {
        case .optionShiftV:  return mods == [.maskAlternate, .maskShift]
        case .commandShiftV: return mods == [.maskCommand, .maskShift]
        case .disabled:      return false
        }
    }
}
