import Foundation
import os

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

// MARK: - アプリの識別

public enum AudioAppIdentity {
    /// ヘルパープロセスを親アプリにまとめるため、実行ファイルのパスから一番外側の .app を返す。
    public static func outermostAppBundlePath(_ executablePath: String) -> String? {
        let parts = executablePath.split(separator: "/", omittingEmptySubsequences: false)
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return parts[...index].joined(separator: "/")
    }

    /// 音声入力の開始・終了音のように、短い合図だけを鳴らす macOS のプロセス。
    /// 再生が始まってからタップを作ると音が消え、音声入力の開始も不安定になるため加工しない。
    public static func isSystemCue(_ id: String) -> Bool {
        // 音声入力の本体も、開始時に自分で音を出すことがある。
        id == "com.apple.inputmethod.ironwood" || (id.hasPrefix("/System/") && id.hasSuffix("/corespeechd"))
    }
}

// MARK: - どの音を加工するか

public struct AudioAppState: Equatable, Sendable {
    public let id: String
    public let processIDs: [UInt32]
    public let isPlaying: Bool
    /// アプリが音を出している装置。分からなければ空で、既定の出力先とみなす。
    public let outputUIDs: Set<String>

    public init(id: String, processIDs: [UInt32], isPlaying: Bool, outputUIDs: Set<String> = []) {
        self.outputUIDs = outputUIDs
        self.id = id
        self.processIDs = processIDs.sorted()
        self.isPlaying = isPlaying
    }
}

/// 鳴り終わってからしばらくは再生中とみなす。曲間などの短い無音でタップを作り直さないため。
public struct PlaybackGrace: Sendable {
    public let duration: TimeInterval
    private var running: Set<String> = []
    private var stoppedAt: [String: Date] = [:]

    public init(duration: TimeInterval) { self.duration = duration }

    /// 猶予中のアプリがあり、あとで確認し直す必要があるか。
    public var isWaiting: Bool { !stoppedAt.isEmpty }

    /// いま鳴っているアプリを渡し、再生中とみなすアプリを受け取る。
    public mutating func update(running now: Set<String>, at date: Date) -> Set<String> {
        for id in running.subtracting(now) { stoppedAt[id] = date }
        stoppedAt = stoppedAt.filter { !now.contains($0.key) && date.timeIntervalSince($0.value) < duration }
        running = now
        return now.union(stoppedAt.keys)
    }
}

public struct TapParameters: Equatable, Sendable {
    public var volume: Double
    public var gains: [Double]

    public init(volume: Double, gains: [Double]) {
        self.volume = volume
        self.gains = gains
    }
}

public struct TapSpec: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        /// 指定したプロセスの音だけ。
        case processes([UInt32])
        /// 指定したプロセス以外のすべての音。
        case allExcept([UInt32])
    }
    public let key: String
    public let target: Target
    public let outputUID: String
    public let parameters: TapParameters
}

public enum TapPlanner {
    public static let restKey = "facet.rest"

    /// 加工が必要な音だけを返す。何も変えないアプリは OS の経路のままにする。
    ///
    /// 全体のタップは出力先を問わずに音を取り込み、既定の出力先へ流す。自分で別の出力先
    /// （ヘッドセットなど）を選んでいるアプリは、音が移らないよう全体から外して個別に流す。
    /// `defaultSubOutputUIDs` は、既定の出力先が複数の装置を束ねたものであるときの中身。
    public static func plan(
        config: SoundConfig,
        apps: [AudioAppState],
        defaultOutputUID: String,
        defaultSubOutputUIDs: Set<String> = [],
        availableOutputUIDs: Set<String>,
        ownProcessIDs: [UInt32]
    ) -> [TapSpec] {
        guard config.enabled else { return [] }
        let globalGains = config.eqEnabled ? config.gains : Equalizer.flat
        var specs: [TapSpec] = []
        var adjustedProcesses: [UInt32] = []
        var othersPlaying = false

        for app in apps {
            // 全体のタップからも外し、鳴っていても全体タップを作る理由にしない。
            if AudioAppIdentity.isSystemCue(app.id) {
                adjustedProcesses += app.processIDs
                continue
            }
            let setting = config.setting(for: app.id)
            let ownGains = setting?.presetID.flatMap { config.preset(id: $0)?.gains }
            let usesDefault = app.outputUIDs.contains { $0 == defaultOutputUID || defaultSubOutputUIDs.contains($0) }
            let elsewhere = app.outputUIDs.filter {
                $0 != defaultOutputUID && !defaultSubOutputUIDs.contains($0) && availableOutputUIDs.contains($0)
            }.sorted()
            let natural = elsewhere.first ?? defaultOutputUID
            let output = setting?.outputDeviceUID
                .flatMap { availableOutputUIDs.contains($0) ? $0 : nil } ?? natural
            let adjusted = setting.map {
                $0.volume != 1 || $0.muted || ownGains != nil || output != natural
            } ?? false
            guard adjusted, let setting else {
                guard natural != defaultOutputUID else {
                    if app.isPlaying { othersPlaying = true }
                    continue
                }
                adjustedProcesses += app.processIDs
                // 複数の装置へ同時に出しているアプリは、1つにまとめると音が移るため加工しない。
                if app.isPlaying, globalGains != Equalizer.flat, !usesDefault, elsewhere.count == 1 {
                    specs.append(TapSpec(
                        key: app.id,
                        target: .processes(app.processIDs),
                        outputUID: natural,
                        parameters: TapParameters(volume: 1, gains: globalGains)
                    ))
                }
                continue
            }
            adjustedProcesses += app.processIDs
            guard app.isPlaying else { continue }
            specs.append(TapSpec(
                key: app.id,
                target: .processes(app.processIDs),
                outputUID: output,
                parameters: TapParameters(volume: setting.muted ? 0 : setting.volume,
                                          gains: ownGains ?? globalGains)
            ))
        }

        // 自分の出力を取り込むと回り続けるため、自分を除外できない間は全体のタップを作らない。
        if globalGains != Equalizer.flat, othersPlaying, !ownProcessIDs.isEmpty {
            specs.append(TapSpec(
                key: restKey,
                target: .allExcept((adjustedProcesses + ownProcessIDs).sorted()),
                outputUID: defaultOutputUID,
                parameters: TapParameters(volume: 1, gains: globalGains)
            ))
        }
        return specs
    }
}

// MARK: - 信号処理

public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    public init() {}

    /// RBJ Audio EQ Cookbook のピーキングフィルタ。
    public static func peaking(frequency: Double, gainDB: Double, sampleRate: Double, q: Double = 1.414) -> BiquadCoefficients {
        var result = BiquadCoefficients()
        // ナイキスト周波数に近い帯域は安定しないため素通しにする。
        guard gainDB != 0, sampleRate > 0, frequency < sampleRate * 0.45 else { return result }
        let a = pow(10, gainDB / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        result.b0 = Float((1 + alpha * a) / a0)
        result.b1 = Float(-2 * cos(w) / a0)
        result.b2 = Float((1 - alpha * a) / a0)
        result.a1 = Float(-2 * cos(w) / a0)
        result.a2 = Float((1 - alpha / a) / a0)
        return result
    }

    public func magnitudeDB(frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        func power(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let re = c0 + c1 * cos(w) + c2 * cos(2 * w)
            let im = c1 * sin(w) + c2 * sin(2 * w)
            return re * re + im * im
        }
        return 10 * log10(power(Double(b0), Double(b1), Double(b2)) / power(1, Double(a1), Double(a2)))
    }
}

/// ステレオの音量とイコライザ。`render` は音声スレッドから呼ぶため、割り当ても待機もしない。
public final class SoundRenderer: @unchecked Sendable {
    private let sampleRate: Double
    private let lock = OSAllocatedUnfairLock()
    private let pendingBands: UnsafeMutablePointer<BiquadCoefficients>
    private let activeBands: UnsafeMutablePointer<BiquadCoefficients>
    private let state: UnsafeMutablePointer<Float>
    private var pendingVolume: Float = 1
    private var pendingBoosted = false
    private var activeVolume: Float = 1
    private var activeBoosted = false
    private var currentVolume: Float = 1
    private var started = false

    private static let channels = 2
    private static let stateCount = channels * Equalizer.bandCount * 2

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        pendingBands = .allocate(capacity: Equalizer.bandCount)
        activeBands = .allocate(capacity: Equalizer.bandCount)
        pendingBands.initialize(repeating: BiquadCoefficients(), count: Equalizer.bandCount)
        activeBands.initialize(repeating: BiquadCoefficients(), count: Equalizer.bandCount)
        state = .allocate(capacity: Self.stateCount)
        state.initialize(repeating: 0, count: Self.stateCount)
    }

    deinit {
        pendingBands.deallocate()
        activeBands.deallocate()
        state.deallocate()
    }

    public func set(_ parameters: TapParameters) {
        let gains = Equalizer.sanitize(parameters.gains)
        lock.lock()
        defer { lock.unlock() }
        for (index, frequency) in Equalizer.frequencies.enumerated() {
            pendingBands[index] = .peaking(frequency: frequency, gainDB: gains[index], sampleRate: sampleRate)
        }
        pendingVolume = Float(parameters.volume)
        pendingBoosted = parameters.volume > 1 || gains.contains { $0 > 0 }
    }

    /// `left`/`right` をその場で加工する。
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        if lock.lockIfAvailable() {
            activeBands.update(from: pendingBands, count: Equalizer.bandCount)
            activeVolume = pendingVolume
            activeBoosted = pendingBoosted
            lock.unlock()
        }
        if !started {
            currentVolume = activeVolume
            started = true
        }
        let startVolume = currentVolume
        // 音量の急変はノイズになるため、1回分のバッファでなだらかに移す。
        let step = (activeVolume - startVolume) / Float(frames)
        for channel in 0..<Self.channels {
            let samples = channel == 0 ? left : right
            for band in 0..<Equalizer.bandCount {
                let c = activeBands[band]
                let offset = (channel * Equalizer.bandCount + band) * 2
                var z1 = state[offset], z2 = state[offset + 1]
                for i in 0..<frames {
                    let x = samples[i]
                    let y = c.b0 * x + z1
                    z1 = c.b1 * x - c.a1 * y + z2
                    z2 = c.b2 * x - c.a2 * y
                    samples[i] = y
                }
                state[offset] = z1.isFinite ? z1 : 0
                state[offset + 1] = z2.isFinite ? z2 : 0
            }
            var volume = startVolume
            for i in 0..<frames {
                volume += step
                let value = samples[i] * volume
                samples[i] = activeBoosted ? Self.softLimit(value) : value
            }
        }
        currentVolume = activeVolume
    }

    /// 持ち上げた信号が割れないよう、上限の手前からなだらかに抑える。
    public static func softLimit(_ value: Float) -> Float {
        let threshold: Float = 0.9
        let magnitude = abs(value)
        guard magnitude > threshold else { return value }
        let limited = threshold + (1 - threshold) * tanhf((magnitude - threshold) / (1 - threshold))
        return value < 0 ? -limited : limited
    }
}
