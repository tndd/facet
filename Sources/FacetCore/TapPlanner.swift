import Foundation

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
