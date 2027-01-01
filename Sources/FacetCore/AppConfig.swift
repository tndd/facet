import Foundation

public enum MenuBarMode: String, Codable, CaseIterable, Sendable {
    case hidden
    case singleIcon
    case expanded

    public var label: String {
        switch self {
        case .hidden: return "非表示（Alfred起動）"
        case .singleIcon: return "単一アイコン"
        case .expanded: return "拡張モード（状態表示のみ）"
        }
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var menuBarMode: MenuBarMode = .singleIcon
    public var remapTopRowWithoutFn: Bool = true
    public var antiSleepOnLaunch: Bool = false
    public var windowControl: WindowControlConfig = WindowControlConfig()
    public var eikana: EikanaConfig = EikanaConfig()
    public var scroll: ScrollConfig = ScrollConfig()
    public var forceTouch: ForceTouchConfig = ForceTouchConfig()
    public var keyBindings: [KeyBindingRule] = AppConfig.defaultKeyBindings()
    public var launcher: LauncherConfig = LauncherConfig()
    public var notes: NotesConfig = NotesConfig()
    public var sound: SoundConfig = SoundConfig()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        menuBarMode = c.value(.menuBarMode, .singleIcon)
        remapTopRowWithoutFn = c.value(.remapTopRowWithoutFn, true)
        antiSleepOnLaunch = c.value(.antiSleepOnLaunch, false)
        windowControl = c.value(.windowControl, WindowControlConfig())
        eikana = c.value(.eikana, EikanaConfig())
        scroll = c.value(.scroll, ScrollConfig())
        forceTouch = c.value(.forceTouch, ForceTouchConfig())
        keyBindings = c.array(.keyBindings, AppConfig.defaultKeyBindings())
        launcher = c.value(.launcher, LauncherConfig())
        notes = c.value(.notes, NotesConfig())
        sound = c.value(.sound, SoundConfig())
    }

    public static func defaultKeyBindings() -> [KeyBindingRule] {
        [
            KeyBindingRule(keyCode: 118, keyLabel: "F4", action: .launchApp(path: "/System/Applications/Utilities/Terminal.app", toggleHide: false)),
            KeyBindingRule(keyCode: 97,  keyLabel: "F6", action: .toggleAppearance),
            KeyBindingRule(keyCode: 98,  keyLabel: "F7", action: .keyboardBacklightDown),
            KeyBindingRule(keyCode: 101, keyLabel: "F9", action: .keyboardBacklightUp)
        ]
    }

    public static func keyName(for keyCode: UInt16) -> String {
        switch keyCode {
        case 122: return "F1"
        case 120: return "F2"
        case 99:  return "F3"
        case 118: return "F4"
        case 96:  return "F5"
        case 97:  return "F6"
        case 98:  return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 53:  return "Esc"
        case 48:  return "Tab"
        case 49:  return "Space"
        case 36:  return "Return"
        case 51:  return "Delete"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default:  return "Key(\(keyCode))"
        }
    }
}

public enum ConfigStore {
    private static let key = "facet.appConfig.v1"
    public static let corruptBackupKey = "facet.appConfig.v1.corruptBackup"
    private static let recoveryKey = "facet.appConfig.v1.recovery"

    /// 読み込みで初期値に戻した項目。利用者が確認するまで残す。空文字列は設定全体を表す。
    public static func recoveredItems(in defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: recoveryKey) ?? []
    }

    public static func acknowledgeRecovery(in defaults: UserDefaults) {
        defaults.removeObject(forKey: recoveryKey)
    }

    public static func load(from defaults: UserDefaults = .standard, recoverOnFailure: Bool = true) -> AppConfig {
        guard defaults.object(forKey: key) != nil else { return AppConfig() }
        do {
            guard let data = defaults.data(forKey: key) else { throw CocoaError(.fileReadCorruptFile) }
            let issues = ConfigDecodingIssues()
            let decoder = JSONDecoder()
            decoder.userInfo[.configIssues] = issues
            let config = try decoder.decode(AppConfig.self, from: data)
            if !issues.paths.isEmpty && recoverOnFailure {
                // 次の保存で失われる部分が出るため、原本を残してから読み取れた内容を書き戻す。
                defaults.set(data, forKey: corruptBackupKey)
                defaults.set(issues.paths, forKey: recoveryKey)
                save(config, to: defaults)
                NSLog("設定の一部を読み込めません: %@", issues.paths.joined(separator: ", "))
            }
            return config
        } catch {
            if recoverOnFailure {
                // Preserve the undecodable payload in a backup key once so future saves are not permanently locked out.
                if let raw = defaults.object(forKey: key) {
                    defaults.set(raw, forKey: corruptBackupKey)
                }
                defaults.removeObject(forKey: key)
                defaults.set([""], forKey: recoveryKey)
                NSLog("設定を読み込めません。既存データをバックアップへ退避しました")
            }
            return AppConfig()
        }
    }

    @discardableResult
    public static func save(_ config: AppConfig, to defaults: UserDefaults = .standard) -> Bool {
        do {
            let data = try JSONEncoder().encode(config)
            defaults.set(data, forKey: key)
            return defaults.data(forKey: key) == data
        } catch {
            NSLog("設定の保存失敗 (%ld)", (error as NSError).code)
            return false
        }
    }
}
