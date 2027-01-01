import Foundation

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

    public init(from decoder: Decoder) throws {
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        moveEnabled = c.value(.moveEnabled, true)
        moveModifier = c.value(.moveModifier, .control)
        resizeEnabled = c.value(.resizeEnabled, true)
        resizeModifier = c.value(.resizeModifier, .option)
        excludedBundleIDs = c.value(.excludedBundleIDs, [])
    }
}

public struct EikanaConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var maxTapDurationMs: Int = 400
    public var swapLeftRight: Bool = false
    public var excludedBundleIDs: [String] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, true)
        maxTapDurationMs = c.value(.maxTapDurationMs, 400)
        swapLeftRight = c.value(.swapLeftRight, false)
        excludedBundleIDs = c.value(.excludedBundleIDs, [])
    }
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
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        reverseMouseVertical = c.value(.reverseMouseVertical, true)
        reverseMouseHorizontal = c.value(.reverseMouseHorizontal, false)
        scrollUnitMode = c.value(.scrollUnitMode, .byLines)
        scrollLines = c.value(.scrollLines, 3.0)
        scrollPixels = c.value(.scrollPixels, 36.0)
        mouseScrollSpeed = c.value(.mouseScrollSpeed, 1.5)
        horizontalSpaceSwitchEnabled = c.value(.horizontalSpaceSwitchEnabled, true)
        horizontalSpaceInvert = c.value(.horizontalSpaceInvert, false)
        horizontalSpaceCooldownMs = c.value(.horizontalSpaceCooldownMs, 280)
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
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, true)
        fingerCount = c.value(.fingerCount, 3)
        requiredStage = c.value(.requiredStage, 2)
        let rawThreshold = c.value(.pressureThreshold, 0.0)
        // Migrate old >0.20 thresholds down cleanly so Stage 2 click triggers reliably right away
        pressureThreshold = rawThreshold > 0.85 ? 0.0 : max(0.0, rawThreshold)
        cooldownMs = c.value(.cooldownMs, 1200)
        action = c.value(.action, .startScreenSaver)
    }
}
