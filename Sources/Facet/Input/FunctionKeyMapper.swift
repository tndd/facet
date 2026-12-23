import Foundation
import FacetCore

/// Maps Apple Silicon top-row special keys (Spotlight F4, Focus F6, Rewind F7, FastForward F9, etc.)
/// via macOS `hidutil` (`UserKeyMapping`) so pressing them WITHOUT `Fn` triggers bound actions cleanly.
final class FunctionKeyMapper {
    private let lock = NSLock()
    private let applyQueue = DispatchQueue(label: "facet.input.hidutil", qos: .utility)
    private var lastAppliedJSON: String?

    /// HID usage codes for Apple Silicon top-row media/special keys -> Standard Keyboard F-key HID usages
    private struct TopRowEntry {
        let virtualKeyCode: UInt16
        let hidFKey: UInt64
        let mediaUsages: [UInt64]
    }

    private static let table: [TopRowEntry] = [
        TopRowEntry(virtualKeyCode: 122, hidFKey: 0x70000003A, mediaUsages: [0xFF00000005, 0xC00000070]),      // F1 (Brightness -)
        TopRowEntry(virtualKeyCode: 120, hidFKey: 0x70000003B, mediaUsages: [0xFF00000004, 0xC0000006F]),      // F2 (Brightness +)
        TopRowEntry(virtualKeyCode: 99,  hidFKey: 0x70000003C, mediaUsages: [0xFF0100000010]),                 // F3 (Mission Control)
        TopRowEntry(virtualKeyCode: 118, hidFKey: 0x70000003D, mediaUsages: [0xFF0100000021, 0xC00000221]),    // F4 (Spotlight)
        TopRowEntry(virtualKeyCode: 96,  hidFKey: 0x70000003E, mediaUsages: [0xC000000CF]),                    // F5 (Dictation)
        TopRowEntry(virtualKeyCode: 97,  hidFKey: 0x70000003F, mediaUsages: [0x10000009B, 0xC0000009B, 0xFF010000009B]), // F6 (Do Not Disturb / Focus)
        TopRowEntry(virtualKeyCode: 98,  hidFKey: 0x700000040, mediaUsages: [0xC000000B4]),                    // F7 (Rewind)
        TopRowEntry(virtualKeyCode: 100, hidFKey: 0x700000041, mediaUsages: [0xC000000CD]),                    // F8 (Play/Pause)
        TopRowEntry(virtualKeyCode: 101, hidFKey: 0x700000042, mediaUsages: [0xC000000B3]),                    // F9 (Fast Forward)
        TopRowEntry(virtualKeyCode: 109, hidFKey: 0x700000043, mediaUsages: [0xC000000E2]),                    // F10 (Mute)
        TopRowEntry(virtualKeyCode: 103, hidFKey: 0x700000044, mediaUsages: [0xC000000EA]),                    // F11 (Vol -)
        TopRowEntry(virtualKeyCode: 111, hidFKey: 0x700000045, mediaUsages: [0xC000000E9])                     // F12 (Vol +)
    ]

    private static let kbdBacklightDownHID: UInt64 = 0xFF00000009
    private static let kbdBacklightUpHID: UInt64 = 0xFF00000008

    /// Returns set of virtual keyCodes handled directly at HID kernel level (so CGEventTap doesn't double-fire).
    private var _hardwareHandledKeyCodes: Set<UInt16> = []
    var hardwareHandledKeyCodes: Set<UInt16> {
        lock.lock()
        defer { lock.unlock() }
        return _hardwareHandledKeyCodes
    }

    func apply(config: AppConfig) {
        var mappings: [[String: UInt64]] = []
        var hwHandled: Set<UInt16> = []

        if config.remapTopRowWithoutFn {
            for rule in config.keyBindings where rule.enabled {
                guard let entry = Self.table.first(where: { $0.virtualKeyCode == rule.keyCode }) else { continue }

                // For Keyboard Backlight Down/Up, map directly to Apple HID vendor illumination codes
                // so macOS shows the native keyboard backlight HUD with zero latency!
                if rule.action == .keyboardBacklightDown {
                    for src in entry.mediaUsages {
                        mappings.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": Self.kbdBacklightDownHID])
                    }
                    mappings.append(["HIDKeyboardModifierMappingSrc": entry.hidFKey, "HIDKeyboardModifierMappingDst": Self.kbdBacklightDownHID])
                    hwHandled.insert(rule.keyCode)
                } else if rule.action == .keyboardBacklightUp {
                    for src in entry.mediaUsages {
                        mappings.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": Self.kbdBacklightUpHID])
                    }
                    mappings.append(["HIDKeyboardModifierMappingSrc": entry.hidFKey, "HIDKeyboardModifierMappingDst": Self.kbdBacklightUpHID])
                    hwHandled.insert(rule.keyCode)
                } else {
                    // Remap top-row media/special usage -> standard F-key so CGEventTap catches it cleanly without Fn!
                    for src in entry.mediaUsages {
                        mappings.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": entry.hidFKey])
                    }
                }
            }
        }

        let payload: [String: Any] = ["UserKeyMapping": mappings]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }

        lock.lock()
        _hardwareHandledKeyCodes = hwHandled
        let changed = (json != lastAppliedJSON)
        if changed {
            lastAppliedJSON = json
        }
        lock.unlock()

        guard changed else { return }

        applyQueue.async {
            _ = ShellCommand.run("/usr/bin/hidutil", ["property", "--set", json], timeout: 4)
        }
    }

    func resetSync() {
        lock.lock()
        let hadApplied = lastAppliedJSON != nil
        lastAppliedJSON = nil
        _hardwareHandledKeyCodes = []
        lock.unlock()

        guard hadApplied else { return }
        applyQueue.sync {
            _ = ShellCommand.run("/usr/bin/hidutil", ["property", "--set", "{\"UserKeyMapping\":[]}"], timeout: 3)
        }
    }
}
