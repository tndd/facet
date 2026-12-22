import AppKit
import Foundation
import FacetCore

/// Detects real conflicts between Facet's selected launcher hotkey and
/// enabled macOS symbolic hotkeys or running launcher apps (Alfred / Raycast).
enum ShortcutConflictDetector {
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    private static let symbolicHotkeyLabels: [String: String] = [
        "60": "入力ソースの切り替え（前）",
        "61": "入力ソースの切り替え（次）",
        "64": "Spotlight 検索",
        "65": "Spotlight（Finder 検索）",
    ]

    static func conflicts(for hotkey: LauncherHotkey) -> [String] {
        let targetKeyCode = Int(hotkey.keyCode)
        let targetModifiers = modifierFlags(for: hotkey)
        var results: [String] = []

        // 1. macOS system symbolic hotkeys (Spotlight, Input Source switching, etc.)
        if let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") {
            for (id, rawEntry) in dict {
                guard let entry = rawEntry as? [String: Any],
                      let enabled = entry["enabled"] as? Bool, enabled,
                      let value = entry["value"] as? [String: Any],
                      let params = value["parameters"] as? [NSNumber],
                      params.count >= 3 else {
                    continue
                }
                let keyCode = params[1].intValue
                let flags = NSEvent.ModifierFlags(rawValue: params[2].uintValue)
                    .intersection(relevantModifiers)
                if keyCode == targetKeyCode && flags == targetModifiers {
                    let label = symbolicHotkeyLabels[id] ?? "システムショートカット"
                    if !results.contains(label) {
                        results.append(label)
                    }
                }
            }
        }

        // 2. Running Alfred
        if isAnyRunning(["com.runningwithcrayons.Alfred", "com.runningwithcrayons.Alfred-3", "com.runningwithcrayons.Alfred-4", "com.runningwithcrayons.Alfred-5"]),
           alfredHotkeyMatches(keyCode: targetKeyCode, modifiers: targetModifiers) {
            results.append("Alfred")
        }

        // 3. Running Raycast
        if isAnyRunning(["com.raycast.macos"]),
           raycastHotkeyMatches(hotkey: hotkey) {
            results.append("Raycast")
        }

        return results
    }

    private static func modifierFlags(for hotkey: LauncherHotkey) -> NSEvent.ModifierFlags {
        switch hotkey {
        case .optionSpace:  return .option
        case .commandSpace: return .command
        case .controlSpace: return .control
        }
    }

    private static func isAnyRunning(_ bundleIDs: [String]) -> Bool {
        bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    private static func alfredHotkeyMatches(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        let localDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Alfred/Alfred.alfredpreferences/preferences/local")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: localDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for child in children {
            let plistURL = child.appendingPathComponent("hotkey/prefs.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let def = root["default"] as? [String: Any],
                  let key = def["key"] as? Int,
                  let mod = def["mod"] as? Int else {
                continue
            }
            let flags = NSEvent.ModifierFlags(rawValue: UInt(mod)).intersection(relevantModifiers)
            if key == keyCode && flags == modifiers {
                return true
            }
        }
        return false
    }

    private static func raycastHotkeyMatches(hotkey: LauncherHotkey) -> Bool {
        guard let raw = UserDefaults(suiteName: "com.raycast.macos")?
            .string(forKey: "raycastGlobalHotkey") else {
            return false
        }
        let prefix: String
        switch hotkey {
        case .optionSpace:  prefix = "Option"
        case .commandSpace: prefix = "Command"
        case .controlSpace: prefix = "Control"
        }
        return raw == "\(prefix)-\(hotkey.keyCode)"
    }
}
