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

public enum ModifierKey: String, Codable, CaseIterable, Sendable {
    case control
    case option
    case command
    case shift

    public var label: String {
        switch self {
        case .control: return "Control (⌃)"
        case .option: return "Option / Alt (⌥)"
        case .command: return "Command (⌘)"
        case .shift: return "Shift (⇧)"
        }
    }
}

public enum ScrollUnitMode: String, Codable, CaseIterable, Sendable {
    case byLines
    case byPixels
    case multiplier

    public var label: String {
        switch self {
        case .byLines: return "行単位（By lines）"
        case .byPixels: return "ピクセル単位（By pixels）"
        case .multiplier: return "倍率（OS標準）"
        }
    }
}

public enum CuratedAction: Codable, Equatable, Hashable, Sendable {
    case keyboardBacklightDown
    case keyboardBacklightUp
    case toggleAppearance
    case launchApp(path: String, toggleHide: Bool)
    case startScreenSaver
    case lockScreen
    case switchSpaceLeft
    case switchSpaceRight
    case displayBrightnessDown
    case displayBrightnessUp
    case volumeDown
    case volumeUp
    case volumeMute
    case eisu
    case kana
    case toggleAntiSleep

    public var displayName: String {
        switch self {
        case .keyboardBacklightDown: return "キーボードバックライトを暗く"
        case .keyboardBacklightUp: return "キーボードバックライトを明るく"
        case .toggleAppearance: return "ライト / ダークモード切替"
        case .launchApp(let path, _):
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return name.isEmpty ? "任意のアプリを起動" : "アプリ起動：\(name)"
        case .startScreenSaver: return "スクリーンセーバー起動"
        case .lockScreen: return "画面をロック"
        case .switchSpaceLeft: return "左の仮想デスクトップへ移動"
        case .switchSpaceRight: return "右の仮想デスクトップへ移動"
        case .displayBrightnessDown: return "画面の輝度を暗く"
        case .displayBrightnessUp: return "画面の輝度を明るく"
        case .volumeDown: return "音量を下げる"
        case .volumeUp: return "音量を上げる"
        case .volumeMute: return "消音（ミュート）"
        case .eisu: return "英数入力 (EISUU)"
        case .kana: return "かな入力 (KANA)"
        case .toggleAntiSleep: return "スリープ防止を切替"
        }
    }

    public static var selectableCatalog: [CuratedAction] {
        [
            .launchApp(path: "/System/Applications/Utilities/Terminal.app", toggleHide: false),
            .toggleAppearance,
            .keyboardBacklightDown,
            .keyboardBacklightUp,
            .startScreenSaver,
            .lockScreen,
            .switchSpaceLeft,
            .switchSpaceRight,
            .displayBrightnessDown,
            .displayBrightnessUp,
            .volumeDown,
            .volumeUp,
            .volumeMute,
            .toggleAntiSleep
        ]
    }
}

public struct KeyBindingRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var keyCode: UInt16
    public var keyLabel: String
    public var action: CuratedAction
    public var enabled: Bool

    public init(id: UUID = UUID(), keyCode: UInt16, keyLabel: String, action: CuratedAction, enabled: Bool = true) {
        self.id = id
        self.keyCode = keyCode
        self.keyLabel = keyLabel
        self.action = action
        self.enabled = enabled
    }
}

public struct WindowControlConfig: Codable, Equatable, Sendable {
    public var moveEnabled: Bool = true
    public var moveModifier: ModifierKey = .control
    public var resizeEnabled: Bool = true
    public var resizeModifier: ModifierKey = .option
    public var excludedBundleIDs: [String] = []
    public init() {}
}

public struct EikanaConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var maxTapDurationMs: Int = 400
    public var swapLeftRight: Bool = false
    public var excludedBundleIDs: [String] = []
    public init() {}
}

public struct ScrollConfig: Codable, Equatable, Sendable {
    public var reverseMouseVertical: Bool = true
    public var reverseMouseHorizontal: Bool = false
    /// Default LinearMouse mode: scroll by discrete lines
    public var scrollUnitMode: ScrollUnitMode = .byLines
    public var scrollLines: Double = 3.0
    public var scrollPixels: Double = 36.0
    public var mouseScrollSpeed: Double = 1.5
    public var horizontalSpaceSwitchEnabled: Bool = true
    public var horizontalSpaceInvert: Bool = false
    public var horizontalSpaceCooldownMs: Int = 280

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reverseMouseVertical = try c.decodeIfPresent(Bool.self, forKey: .reverseMouseVertical) ?? true
        reverseMouseHorizontal = try c.decodeIfPresent(Bool.self, forKey: .reverseMouseHorizontal) ?? false
        scrollUnitMode = try c.decodeIfPresent(ScrollUnitMode.self, forKey: .scrollUnitMode) ?? .byLines
        scrollLines = try c.decodeIfPresent(Double.self, forKey: .scrollLines) ?? 3.0
        scrollPixels = try c.decodeIfPresent(Double.self, forKey: .scrollPixels) ?? 36.0
        mouseScrollSpeed = try c.decodeIfPresent(Double.self, forKey: .mouseScrollSpeed) ?? 1.5
        horizontalSpaceSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .horizontalSpaceSwitchEnabled) ?? true
        horizontalSpaceInvert = try c.decodeIfPresent(Bool.self, forKey: .horizontalSpaceInvert) ?? false
        horizontalSpaceCooldownMs = try c.decodeIfPresent(Int.self, forKey: .horizontalSpaceCooldownMs) ?? 280
    }
}

public struct ForceTouchConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var fingerCount: Int = 3
    /// Hardware Force Touch stage required: 2 = deep Force Click (default), 1 = normal click
    public var requiredStage: Int = 2
    /// Additional pressure within the required stage (0.0 = fire immediately on Stage 2 click!)
    public var pressureThreshold: Double = 0.0
    public var cooldownMs: Int = 1200
    public var action: CuratedAction = .startScreenSaver

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        fingerCount = try c.decodeIfPresent(Int.self, forKey: .fingerCount) ?? 3
        requiredStage = try c.decodeIfPresent(Int.self, forKey: .requiredStage) ?? 2
        let rawThreshold = try c.decodeIfPresent(Double.self, forKey: .pressureThreshold) ?? 0.0
        // Migrate old >0.20 thresholds down cleanly so Stage 2 click triggers reliably right away
        pressureThreshold = rawThreshold > 0.85 ? 0.0 : max(0.0, rawThreshold)
        cooldownMs = try c.decodeIfPresent(Int.self, forKey: .cooldownMs) ?? 1200
        action = try c.decodeIfPresent(CuratedAction.self, forKey: .action) ?? .startScreenSaver
    }
}

public enum LauncherHotkey: String, Codable, CaseIterable, Sendable {
    case optionSpace
    case commandSpace
    case controlSpace

    public var label: String {
        switch self {
        case .optionSpace:  return "⌥ Space"
        case .commandSpace: return "⌘ Space"
        case .controlSpace: return "⌃ Space"
        }
    }

    public var keyCode: UInt16 { 49 } // kVK_Space
}

public enum ClipboardHotkey: String, Codable, CaseIterable, Sendable {
    case optionShiftV
    case commandShiftV
    case disabled

    public var label: String {
        switch self {
        case .optionShiftV:  return "⌥ ⇧ V"
        case .commandShiftV: return "⌘ ⇧ V"
        case .disabled:      return "オフ"
        }
    }

    public var keyCode: UInt16 { 9 } // kVK_ANSI_V
}

public struct LauncherConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var hotkey: LauncherHotkey = .optionSpace
    public var maxVisibleResults: Int = 5
    /// Normalized display scale where `1.0` (100%) is the standard comfortable launcher size.
    public var uiScale: Double = 1.0
    /// Normalized horizontal width factor where `1.0` (100%) is the default sleek width.
    public var widthScale: Double = 1.0
    /// Tint opacity overlaid on the translucent glass backdrop (`0.0` pure glass .. `0.85` dense glass).
    public var backdropOpacity: Double = 0.45
    /// Width in points when the launcher morphs into Quick Terminal mode (`t `).
    public var terminalWidth: Double = 820
    /// Height in points when the launcher morphs into Quick Terminal mode (`t `).
    public var terminalHeight: Double = 520
    public var forceAsciiInputSource: Bool = true
    public var clipboardEnabled: Bool = true
    public var clipboardHotkey: ClipboardHotkey = .optionShiftV
    public var clipboardMaxItems: Int = 50
    public var autoPasteClipboard: Bool = false
    public var includeSystemSettings: Bool = true

    public static let uiScaleRange: ClosedRange<Double> = 0.75...1.4
    public static let widthScaleRange: ClosedRange<Double> = 0.7...1.5
    public static let scaleStepPercent = 5

    /// 百分率の整数で増減し、範囲内に収める（小数の誤差を溜めない）。
    public static func steppedScale(from current: Double, deltaPercent: Int, in range: ClosedRange<Double>) -> Double {
        let next = Int((current * 100).rounded()) + deltaPercent
        let lower = Int((range.lowerBound * 100).rounded())
        let upper = Int((range.upperBound * 100).rounded())
        return Double(max(lower, min(upper, next))) / 100
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hotkey = try c.decodeIfPresent(LauncherHotkey.self, forKey: .hotkey) ?? .optionSpace
        maxVisibleResults = max(3, min(12, try c.decodeIfPresent(Int.self, forKey: .maxVisibleResults) ?? 5))
        let rawScale = try c.decodeIfPresent(Double.self, forKey: .uiScale) ?? 1.0
        uiScale = max(Self.uiScaleRange.lowerBound, min(Self.uiScaleRange.upperBound, rawScale))
        let rawWidth = try c.decodeIfPresent(Double.self, forKey: .widthScale) ?? 1.0
        widthScale = max(Self.widthScaleRange.lowerBound, min(Self.widthScaleRange.upperBound, rawWidth))
        let rawBackdrop = try c.decodeIfPresent(Double.self, forKey: .backdropOpacity) ?? 0.45
        backdropOpacity = max(0.0, min(0.85, rawBackdrop))
        let rawTermW = try c.decodeIfPresent(Double.self, forKey: .terminalWidth) ?? 820
        terminalWidth = max(540, min(1440, rawTermW))
        let rawTermH = try c.decodeIfPresent(Double.self, forKey: .terminalHeight) ?? 520
        terminalHeight = max(320, min(960, rawTermH))
        forceAsciiInputSource = try c.decodeIfPresent(Bool.self, forKey: .forceAsciiInputSource) ?? true
        clipboardEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardEnabled) ?? true
        clipboardHotkey = try c.decodeIfPresent(ClipboardHotkey.self, forKey: .clipboardHotkey) ?? .optionShiftV
        clipboardMaxItems = max(10, min(200, try c.decodeIfPresent(Int.self, forKey: .clipboardMaxItems) ?? 50))
        autoPasteClipboard = try c.decodeIfPresent(Bool.self, forKey: .autoPasteClipboard) ?? false
        includeSystemSettings = try c.decodeIfPresent(Bool.self, forKey: .includeSystemSettings) ?? true
    }
}

public enum QuickNotePrefixValidationError: Error, Equatable, Sendable {
    case empty
    case containsWhitespace
    case invalidLeadingCharacter
    case tooLong
    case reserved(String)
    case duplicate(String)

    public var message: String {
        switch self {
        case .empty:
            return "ショートカットを入力してください。"
        case .containsWhitespace:
            return "スペースや改行は含められません。"
        case .invalidLeadingCharacter:
            return "先頭に「'」は使用できません（ファイル検索と競合します）。"
        case .tooLong:
            return "12文字以内で入力してください。"
        case .reserved(let token):
            return "「\(token)」は他のランチャー機能で使用されているため設定できません。"
        case .duplicate(let token):
            return "「\(token)」はすでに登録されています。"
        }
    }
}

public struct NotesConfig: Codable, Equatable, Sendable {
    public static let defaultDetailUIScale: Double = 1.0
    public static let minDetailUIScale: Double = 0.75
    public static let maxDetailUIScale: Double = 1.40
    public static let detailUIScaleStepPercent: Int = 5

    public static let defaultBodyFontSizePx: Double = 16.0
    public static let minBodyFontSizePx: Double = 10.0
    public static let maxBodyFontSizePx: Double = 24.0
    /// Baseline reference size (`14 px` = `1.0x`) used to keep proportional typography consistent across px settings.
    public static let typographyReferencePx: Double = 14.0

    public static let defaultQuickNotePrefixes: [String] = ["k", "n", "m"]
    public static let reservedLauncherPrefixes: Set<String> = ["f", "cb", "clip", "t"]
    public static let maxQuickNotePrefixLength: Int = 12

    /// Normalized UI layout scale for the notes board and detail editor (`1.0` = 100%).
    public var detailUIScale: Double = NotesConfig.defaultDetailUIScale
    /// Base body font size in px for the notes board and detail editor (other text scales proportionally).
    public var bodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx
    /// Launcher prefixes (`<prefix> + Space`) that enter Quick Note mode.
    public var quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes

    enum CodingKeys: String, CodingKey {
        case detailUIScale
        case bodyFontSizePx
        case quickNotePrefixes
        /// Legacy key retained for backward-compatible decoding.
        case fontScale
    }

    public init(
        detailUIScale: Double = NotesConfig.defaultDetailUIScale,
        bodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx,
        quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes
    ) {
        self.detailUIScale = Self.clampDetailUIScale(detailUIScale)
        self.bodyFontSizePx = Self.clampBodyFontSizePx(bodyFontSizePx)
        self.quickNotePrefixes = Self.sanitizeQuickNotePrefixes(quickNotePrefixes)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawScale = try c.decodeIfPresent(Double.self, forKey: .detailUIScale) ?? Self.defaultDetailUIScale
        detailUIScale = Self.clampDetailUIScale(rawScale)

        if let rawPx = try c.decodeIfPresent(Double.self, forKey: .bodyFontSizePx) {
            bodyFontSizePx = Self.clampBodyFontSizePx(rawPx)
        } else if let legacyFontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) {
            let clampedLegacy = max(0.75, min(1.4, legacyFontScale))
            bodyFontSizePx = Self.clampBodyFontSizePx((Self.defaultBodyFontSizePx * clampedLegacy).rounded())
        } else {
            bodyFontSizePx = Self.defaultBodyFontSizePx
        }

        if let decodedPrefixes = try c.decodeIfPresent([String].self, forKey: .quickNotePrefixes) {
            quickNotePrefixes = Self.sanitizeQuickNotePrefixes(decodedPrefixes)
        } else {
            quickNotePrefixes = Self.defaultQuickNotePrefixes
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(detailUIScale, forKey: .detailUIScale)
        try c.encode(bodyFontSizePx, forKey: .bodyFontSizePx)
        try c.encode(quickNotePrefixes, forKey: .quickNotePrefixes)
    }

    public static func clampDetailUIScale(_ value: Double) -> Double {
        let clamped = max(minDetailUIScale, min(maxDetailUIScale, value))
        return (clamped * 100.0).rounded() / 100.0
    }

    public static func steppedDetailUIScale(from current: Double, deltaPercent: Int) -> Double {
        let currentPercent = Int((current * 100.0).rounded())
        let minPercent = Int((minDetailUIScale * 100.0).rounded())
        let maxPercent = Int((maxDetailUIScale * 100.0).rounded())
        let next = max(minPercent, min(maxPercent, currentPercent + deltaPercent))
        return Double(next) / 100.0
    }

    public static func clampBodyFontSizePx(_ value: Double) -> Double {
        max(minBodyFontSizePx, min(maxBodyFontSizePx, value.rounded()))
    }

    public static func steppedBodyFontSizePx(from current: Double, deltaPx: Int) -> Double {
        clampBodyFontSizePx(current.rounded() + Double(deltaPx))
    }

    public static func validateQuickNotePrefix(
        _ raw: String,
        existing: [String] = []
    ) -> Result<String, QuickNotePrefixValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        if trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return .failure(.containsWhitespace)
        }
        if trimmed.hasPrefix("'") {
            return .failure(.invalidLeadingCharacter)
        }
        let token = trimmed.lowercased()
        if token.count > maxQuickNotePrefixLength {
            return .failure(.tooLong)
        }
        if reservedLauncherPrefixes.contains(token) {
            return .failure(.reserved(token))
        }
        if existing.contains(where: { $0.lowercased() == token }) {
            return .failure(.duplicate(token))
        }
        return .success(token)
    }

    public static func sanitizeQuickNotePrefixes(_ raw: [String]) -> [String] {
        var result: [String] = []
        for entry in raw {
            if case .success(let token) = validateQuickNotePrefix(entry, existing: result) {
                result.append(token)
            }
        }
        return result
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

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        menuBarMode = try c.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode) ?? .singleIcon
        remapTopRowWithoutFn = try c.decodeIfPresent(Bool.self, forKey: .remapTopRowWithoutFn) ?? true
        antiSleepOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .antiSleepOnLaunch) ?? false
        windowControl = try c.decodeIfPresent(WindowControlConfig.self, forKey: .windowControl) ?? WindowControlConfig()
        eikana = try c.decodeIfPresent(EikanaConfig.self, forKey: .eikana) ?? EikanaConfig()
        scroll = try c.decodeIfPresent(ScrollConfig.self, forKey: .scroll) ?? ScrollConfig()
        forceTouch = try c.decodeIfPresent(ForceTouchConfig.self, forKey: .forceTouch) ?? ForceTouchConfig()
        keyBindings = try c.decodeIfPresent([KeyBindingRule].self, forKey: .keyBindings) ?? AppConfig.defaultKeyBindings()
        launcher = try c.decodeIfPresent(LauncherConfig.self, forKey: .launcher) ?? LauncherConfig()
        notes = try c.decodeIfPresent(NotesConfig.self, forKey: .notes) ?? NotesConfig()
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
    private static let corruptBackupKey = "facet.appConfig.v1.corruptBackup"

    public static func load(from defaults: UserDefaults = .standard, recoverOnFailure: Bool = true) -> AppConfig {
        guard defaults.object(forKey: key) != nil else { return AppConfig() }
        do {
            guard let data = defaults.data(forKey: key) else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            if recoverOnFailure {
                // Preserve the undecodable payload in a backup key once so future saves are not permanently locked out.
                if let raw = defaults.object(forKey: key) {
                    defaults.set(raw, forKey: corruptBackupKey)
                }
                defaults.removeObject(forKey: key)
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
