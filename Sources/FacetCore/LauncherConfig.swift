import Foundation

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
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, true)
        hotkey = c.value(.hotkey, .optionSpace)
        maxVisibleResults = max(3, min(12, c.value(.maxVisibleResults, 5)))
        let rawScale = c.value(.uiScale, 1.0)
        uiScale = max(Self.uiScaleRange.lowerBound, min(Self.uiScaleRange.upperBound, rawScale))
        let rawWidth = c.value(.widthScale, 1.0)
        widthScale = max(Self.widthScaleRange.lowerBound, min(Self.widthScaleRange.upperBound, rawWidth))
        let rawBackdrop = c.value(.backdropOpacity, 0.45)
        backdropOpacity = max(0.0, min(0.85, rawBackdrop))
        let rawTermW = c.value(.terminalWidth, 820.0)
        terminalWidth = max(540, min(1440, rawTermW))
        let rawTermH = c.value(.terminalHeight, 520.0)
        terminalHeight = max(320, min(960, rawTermH))
        forceAsciiInputSource = c.value(.forceAsciiInputSource, true)
        clipboardEnabled = c.value(.clipboardEnabled, true)
        clipboardHotkey = c.value(.clipboardHotkey, .optionShiftV)
        clipboardMaxItems = max(10, min(200, c.value(.clipboardMaxItems, 50)))
        autoPasteClipboard = c.value(.autoPasteClipboard, false)
        includeSystemSettings = c.value(.includeSystemSettings, true)
    }
}
