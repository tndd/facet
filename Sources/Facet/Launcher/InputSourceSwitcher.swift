import Carbon
import Foundation

/// Instant, zero-polling macOS Text Input Source (TIS) switcher.
/// Saves the active keyboard input source when the launcher opens, switches to an ASCII/English
/// input source immediately, and restores the original input source when the launcher closes.
@MainActor
final class InputSourceSwitcher {
    private var savedSourceID: String?

    /// Switches to ASCII/English input source and remembers the previous source for restoration.
    /// Safe to call multiple times while the launcher is already open (keeps the original saved source).
    func switchToASCIIAndRememberCurrent() {
        if savedSourceID != nil { return }

        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let currentID = sourceID(of: current) else {
            return
        }

        // If already in an ASCII-capable non-Japanese-Kana mode, nothing to switch or restore.
        if isPlainASCIISource(currentID) {
            return
        }

        guard let target = findPreferredASCIISource(),
              let targetID = sourceID(of: target),
              targetID != currentID else {
            return
        }

        savedSourceID = currentID
        TISSelectInputSource(target)
    }

    /// Restores the previously saved input source if one was changed by `switchToASCIIAndRememberCurrent()`.
    func restorePreviousIfNeeded() {
        guard let previousID = savedSourceID else { return }
        savedSourceID = nil

        if let source = findSource(withID: previousID) {
            TISSelectInputSource(source)
        }
    }

    private func sourceID(of source: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private func isPlainASCIISource(_ id: String) -> Bool {
        let lower = id.lowercased()
        // Kotoeri / ATOK / Google IME Japanese modes report Japanese/Hiragana/Katakana in their ID.
        if lower.contains("japanese") || lower.contains("hiragana") || lower.contains("katakana") {
            return false
        }
        if lower.contains("romantyping.roman") || lower.hasSuffix(".roman") || lower.contains("keylayout.") {
            return true
        }
        return false
    }

    private func findPreferredASCIISource() -> TISInputSource? {
        // 1. Prefer the system's ASCII-capable keyboard input source directly (fast O(1) lookup).
        if let ascii = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() {
            return ascii
        }
        // 2. Fallback: search enabled keyboard input sources for ABC / US / Roman.
        let filter = [kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        guard let cfList = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }
        for src in cfList {
            if let id = sourceID(of: src), isPlainASCIISource(id) {
                return src
            }
        }
        return nil
    }

    private func findSource(withID targetID: String) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID: targetID] as CFDictionary
        guard let cfList = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }
        return cfList.first
    }
}
