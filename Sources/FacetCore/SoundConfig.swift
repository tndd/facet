import Foundation

// MARK: - 設定

public struct EQPreset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var gains: [Double]

    public init(id: String, name: String, gains: [Double]) {
        self.id = id
        self.name = name
        self.gains = Equalizer.sanitize(gains)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            gains: try c.decode([Double].self, forKey: .gains)
        )
    }
}

public enum Equalizer {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let bandCount = 10
    public static let maxGain: Double = 12
    public static let flat = [Double](repeating: 0, count: bandCount)

    public static let builtInPresets: [EQPreset] = [
        EQPreset(id: "punch", name: "メリハリ", gains: [5, 4, 2, 0, -2, -2, 0, 2, 4, 5]),
        EQPreset(id: "bass", name: "低音強調", gains: [5, 6, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "voice", name: "声を聞きやすく", gains: [-4, -3, -2, 0, 2, 4, 4, 2, 0, -1]),
        EQPreset(id: "treble", name: "高音強調", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 5])
    ]

    public static func builtInPreset(id: String) -> EQPreset? { builtInPresets.first { $0.id == id } }

    /// 帯域数をそろえ、範囲外の値を丸める。
    public static func sanitize(_ gains: [Double]) -> [Double] {
        (0..<bandCount).map { index in
            guard index < gains.count, gains[index].isFinite else { return 0 }
            return max(-maxGain, min(maxGain, gains[index]))
        }
    }
}

public struct AppSoundSetting: Codable, Equatable, Sendable, Identifiable {
    /// バンドル ID。取得できないプロセスは実行ファイルのパス。
    public var id: String
    public var name: String
    public var volume: Double
    public var muted: Bool
    /// nil は全体のイコライザに従う。
    public var presetID: String?
    /// nil はアプリ自身が選んでいる出力先のまま。
    public var outputDeviceUID: String?

    public static let maxVolume: Double = 1.5

    public init(id: String, name: String, volume: Double = 1, muted: Bool = false,
                presetID: String? = nil, outputDeviceUID: String? = nil) {
        self.id = id
        self.name = name
        self.volume = Self.clampVolume(volume)
        self.muted = muted
        self.presetID = presetID
        self.outputDeviceUID = outputDeviceUID
    }

    public init(from decoder: Decoder) throws {
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        id = c.value(.id, "")
        name = c.value(.name, id)
        volume = Self.clampVolume(c.value(.volume, 1))
        muted = c.value(.muted, false)
        presetID = c.value(.presetID, nil)
        outputDeviceUID = c.value(.outputDeviceUID, nil)
    }

    public var isDefault: Bool {
        volume == 1 && !muted && presetID == nil && outputDeviceUID == nil
    }

    public static func clampVolume(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return (max(0, min(maxVolume, value)) * 100).rounded() / 100
    }
}

public struct SoundConfig: Codable, Equatable, Sendable {
    /// アプリ別の音量とイコライザを使うか。
    public var enabled: Bool = false
    public var eqEnabled: Bool = false
    public var gains: [Double] = Equalizer.flat
    /// 追加したプリセットと、標準プリセットを書き換えた内容（同じ ID）。
    public var customPresets: [EQPreset] = []
    /// 全体のイコライザで選んでいるプリセット。`gains` は保存前の調整で食い違うことがある。
    public private(set) var selectedPresetID: String?
    /// 編集中の名前。保存するまではアプリ別設定や元のプリセットに反映しない。
    public var draftName: String?
    public var apps: [AppSoundSetting] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try LenientContainer(decoder, keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, false)
        eqEnabled = c.value(.eqEnabled, false)
        gains = Equalizer.sanitize(c.value(.gains, Equalizer.flat))
        customPresets = c.array(.customPresets, [])
        apps = c.array(.apps, []).filter { !$0.id.isEmpty }
        draftName = c.value(.draftName, nil)
        // 以前の設定は選択を持たないので、値が一致するプリセットを選んでいたとみなす。
        selectedPresetID = c.value(.selectedPresetID, nil) ?? presets.first { $0.gains == gains }?.id
    }

    /// 標準プリセット（書き換えがあればその内容）に続けて、追加したプリセットを並べる。
    public var presets: [EQPreset] {
        Equalizer.builtInPresets.map { builtIn in customPresets.first { $0.id == builtIn.id } ?? builtIn }
            + customPresets.filter { Equalizer.builtInPreset(id: $0.id) == nil }
    }

    public func preset(id: String) -> EQPreset? { presets.first { $0.id == id } }

    public var selectedPreset: EQPreset? { selectedPresetID.flatMap { preset(id: $0) } }

    /// 選んでいるプリセットから調整して、まだ保存していない。
    public var hasUnsavedGains: Bool { selectedPreset.map { $0.gains != gains } ?? (gains != Equalizer.flat) }

    public func isModifiedBuiltIn(id: String) -> Bool {
        Equalizer.builtInPreset(id: id) != nil && customPresets.contains { $0.id == id }
    }

    public var editedName: String {
        (draftName ?? selectedPreset?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasUnsavedChanges: Bool {
        hasUnsavedGains || editedName != (selectedPreset?.name ?? "")
    }

    public mutating func revertPreset() {
        draftName = nil
        gains = selectedPreset?.gains ?? Equalizer.flat
    }

    public mutating func selectPreset(id: String, discardingChanges: Bool = false) {
        guard preset(id: id) != nil else { return }
        if selectedPresetID != id {
            guard discardingChanges || !hasUnsavedChanges else { return }
            selectedPresetID = id
            revertPreset()
        }
        eqEnabled = true
    }

    public func setting(for id: String) -> AppSoundSetting? { apps.first { $0.id == id } }

    /// 初期状態に戻ったアプリは一覧から外す。
    public mutating func update(app id: String, name: String, _ change: (inout AppSoundSetting) -> Void) {
        var setting = setting(for: id) ?? AppSoundSetting(id: id, name: name)
        change(&setting)
        setting.volume = AppSoundSetting.clampVolume(setting.volume)
        // 操作中に一覧の並びが動かないよう、既存の設定は元の位置で置き換える。
        if let index = apps.firstIndex(where: { $0.id == id }) {
            if setting.isDefault { apps.remove(at: index) } else { apps[index] = setting }
        } else if !setting.isDefault {
            apps.append(setting)
        }
    }

    public mutating func resetApps() { apps.removeAll() }

    /// いまの調整を、選んでいるプリセットへ上書きする。
    public mutating func saveSelectedPreset() {
        guard var preset = selectedPreset, !editedName.isEmpty else { return }
        preset.name = editedName
        draftName = nil
        preset.gains = gains
        store(preset)
    }

    public mutating func createPreset(discardingChanges: Bool = false) {
        guard discardingChanges || !hasUnsavedChanges else { return }
        addPreset(name: "新しいプリセット", gains: Equalizer.flat)
    }

    public mutating func savePresetAsCopy() {
        let name: String
        if !editedName.isEmpty, editedName != selectedPreset?.name {
            name = editedName
        } else if let preset = selectedPreset {
            name = "\(preset.name) のコピー"
        } else {
            name = "新しいプリセット"
        }
        addPreset(name: name, gains: gains)
    }

    /// プリセットを追加して選ぶ。名前が重なるときは番号を付ける。
    private mutating func addPreset(name: String, gains: [Double]) {
        let id = UUID().uuidString
        let names = Set(presets.map(\.name))
        var unique = name
        var number = 2
        while names.contains(unique) {
            unique = "\(name) \(number)"
            number += 1
        }
        customPresets.append(EQPreset(id: id, name: unique, gains: gains))
        selectPreset(id: id, discardingChanges: true)
    }

    /// 追加したプリセットは削除し、標準プリセットは初期状態に戻す。
    public mutating func removePreset(id: String) {
        customPresets.removeAll { $0.id == id }
        if selectedPresetID == id, let next = preset(id: id) ?? presets.first {
            selectedPresetID = next.id
            revertPreset()
        }
        guard preset(id: id) == nil else { return }
        for app in apps where app.presetID == id {
            update(app: app.id, name: app.name) { $0.presetID = nil }
        }
    }

    private mutating func store(_ preset: EQPreset) {
        let index = customPresets.firstIndex { $0.id == preset.id }
        // 標準と同じ内容に戻ったら、書き換えを残さない。
        if preset == Equalizer.builtInPreset(id: preset.id) {
            if let index { customPresets.remove(at: index) }
        } else if let index {
            customPresets[index] = preset
        } else {
            customPresets.append(preset)
        }
    }
}
