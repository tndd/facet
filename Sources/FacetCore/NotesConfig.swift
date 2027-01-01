import Foundation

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
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        let rawScale = c.value(.detailUIScale, Self.defaultDetailUIScale)
        detailUIScale = Self.clampDetailUIScale(rawScale)

        if let rawPx: Double = c.value(.bodyFontSizePx, nil) {
            bodyFontSizePx = Self.clampBodyFontSizePx(rawPx)
        } else if let legacyFontScale: Double = c.value(.fontScale, nil) {
            let clampedLegacy = max(0.75, min(1.4, legacyFontScale))
            bodyFontSizePx = Self.clampBodyFontSizePx((Self.defaultBodyFontSizePx * clampedLegacy).rounded())
        } else {
            bodyFontSizePx = Self.defaultBodyFontSizePx
        }

        if let decodedPrefixes: [String] = c.value(.quickNotePrefixes, nil) {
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
