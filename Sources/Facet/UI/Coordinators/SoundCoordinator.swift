import AppKit
import AudioToolbox
import CoreAudio
import FacetCore

struct SoundAppRow: Identifiable, Equatable {
    let id: String
    let name: String
    let bundlePath: String
    let isPlaying: Bool
}

@MainActor
final class SoundStore: ObservableObject {
    @Published var permission: AudioCapturePermission.Status = .undetermined
    /// 音を出しているアプリと、設定を持つ起動中のアプリ。
    @Published var apps: [SoundAppRow] = []
    @Published var outputs: [AudioOutputDevice] = []
    /// 既定の出力装置の音量。装置が音量を持たなければ nil。
    @Published var masterVolume: Double?
    @Published var masterMuted = false
    @Published var errorMessage: String?
}

/// 出力装置と音声プロセスを監視し、加工が必要な間だけタップを作る。
@MainActor
final class SoundCoordinator {
    let store = SoundStore()
    /// ステージング版は本番版と二重にタップしないよう、音を加工しない。
    private let processingAllowed: Bool
    private var config = SoundConfig()
    private var running = false
    private let catalog = AudioProcessCatalog()
    private var sessions: [String: AnyObject] = [:]
    private var systemListeners: [AudioPropertyListener] = []
    private var deviceListeners: [AudioPropertyListener] = []
    private var processListeners: [AudioObjectID: [AudioPropertyListener]] = [:]
    private var grace = PlaybackGrace(duration: 5)
    /// 直前に調べた音声プロセス。設定だけが変わったときは調べ直さない。
    private var knownProcesses: [AudioProcessCatalog.Process] = []
    /// 開始に失敗した内容。集約デバイスの作成と破棄も装置の変更として通知されるため、
    /// 同じ内容で試し続けると終わらなくなる。画面を開くか復帰するまで再試行しない。
    private var failed: [String: (spec: TapSpec, message: String)] = [:]
    /// 操作の途中で初期状態に戻ったアプリ。画面を開き直すまで一覧に残す。
    private var pinnedApps: Set<String> = []
    /// アプリごとの、最後に音を出していた装置。再開した瞬間に別の装置へ流さないよう、停止中も覚えておく。
    private var lastOutputs: [String: Set<String>] = [:]
    private var lastDefaultOutput: AudioObjectID?
    private var pendingIdleCheck: DispatchWorkItem?

    init(processingAllowed: Bool) {
        self.processingAllowed = processingAllowed
    }

    func start(config: SoundConfig) {
        guard !running else { return }
        running = true
        self.config = config
        systemListeners = [
            AudioPropertyListener(AudioHAL.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.devicesChanged() },
            AudioPropertyListener(AudioHAL.system, kAudioHardwarePropertyDevices) { [weak self] in self?.devicesChanged() }
        ]
        if #available(macOS 14.2, *) {
            systemListeners.append(AudioPropertyListener(AudioHAL.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.reconcile() })
        }
        devicesChanged()
    }

    func stop() {
        running = false
        pendingIdleCheck?.cancel()
        systemListeners = []
        deviceListeners = []
        processListeners = [:]
        sessions = [:]
        knownProcesses = []
    }

    func apply(_ config: SoundConfig) {
        // 名前の入力だけで音声処理を再構成しない。
        var config = config
        config.draftName = nil
        guard config != self.config else { return }
        pinnedApps.formUnion(Set(self.config.apps.map(\.id)).subtracting(config.apps.map(\.id)))
        let rescan = config.enabled != self.config.enabled
        self.config = config
        reconcile(rescan: rescan)
    }

    /// 音量・出力装置・再生アプリは各リスナーが更新している。通知のない許可だけを
    /// 表示と並行して調べ、変更時は最新の状態を改めて読み直す。
    func dashboardWillOpen() {
        guard pinnedApps.isEmpty, failed.isEmpty else {
            refresh()
            return
        }
        Task { [weak self] in
            let permission = await Task.detached { AudioCapturePermission.status }.value
            guard let self, running, permission != store.permission else { return }
            reconcile()
        }
    }

    /// 画面を開くときに、通知の来ない許可の状態を確認し直す。
    func refresh() {
        pinnedApps = []
        failed = [:]
        readMasterVolume()
        reconcile()
    }

    /// スリープ復帰後は装置が作り直されていることがある。
    func restart() {
        sessions = [:]
        failed = [:]
        devicesChanged()
    }

    func requestAccess() {
        guard AudioCapturePermission.status != .denied else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
            return
        }
        AudioCapturePermission.request { [weak self] in self?.refresh() }
    }

    // MARK: - 全体の音量（装置の音量をそのまま操作する）

    func setMasterVolume(_ value: Double) {
        guard let device = AudioHAL.defaultOutputDevice else { return }
        AudioHAL.write(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                       scope: kAudioObjectPropertyScopeOutput, value: Float32(max(0, min(1, value))))
        if store.masterMuted && value > 0 { toggleMasterMute() }
        store.masterVolume = value
    }

    func toggleMasterMute() {
        guard let device = AudioHAL.defaultOutputDevice else { return }
        AudioHAL.write(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput,
                       value: UInt32(store.masterMuted ? 0 : 1))
        readMasterVolume()
    }

    private func readMasterVolume() {
        let device = AudioHAL.defaultOutputDevice
        let selector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        var volume: Double?
        if let device, AudioHAL.isSettable(device, selector, scope: kAudioObjectPropertyScopeOutput) {
            volume = AudioHAL.read(device, selector, scope: kAudioObjectPropertyScopeOutput, default: Float32(0)).map(Double.init)
        }
        let muted = device.flatMap {
            AudioHAL.read($0, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0))
        } ?? 0
        if store.masterVolume != volume { store.masterVolume = volume }
        if store.masterMuted != (muted != 0) { store.masterMuted = muted != 0 }
    }

    private func devicesChanged() {
        guard running else { return }
        store.outputs = AudioHAL.outputDevices()
        // 既定に従うアプリを、古い装置を選んでいるアプリと取り違えない。
        if lastDefaultOutput != AudioHAL.defaultOutputDevice {
            lastDefaultOutput = AudioHAL.defaultOutputDevice
            lastOutputs = [:]
        }
        deviceListeners = []
        if let device = AudioHAL.defaultOutputDevice {
            deviceListeners = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute].map {
                AudioPropertyListener(device, $0, scope: kAudioObjectPropertyScopeOutput) { [weak self] in self?.readMasterVolume() }
            }
        }
        readMasterVolume()
        reconcile()
    }

    // MARK: - タップの過不足を合わせる

    private func reconcile(rescan: Bool = true) {
        guard running else { return }
        let permission = AudioCapturePermission.status
        if store.permission != permission { store.permission = permission }
        guard #available(macOS 14.2, *), config.enabled else {
            sessions = [:]
            processListeners = [:]
            if !store.apps.isEmpty { store.apps = [] }
            if store.errorMessage != nil { store.errorMessage = nil }
            return
        }

        if rescan { knownProcesses = catalog.processes() }
        let processes = knownProcesses
        let objectIDs = Set(processes.map(\.objectID))
        processListeners = processListeners.filter { objectIDs.contains($0.key) }
        for id in objectIDs where processListeners[id] == nil {
            processListeners[id] = [
                AudioPropertyListener(id, kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.reconcile() },
                AudioPropertyListener(id, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput) { [weak self] in self?.reconcile() }
            ]
        }

        let playing = grace.update(running: Set(processes.filter(\.isRunningOutput).map(\.identity.id)), at: Date())
        var states: [AudioAppState] = []
        var rows: [SoundAppRow] = []
        for (id, group) in Dictionary(grouping: processes, by: \.identity.id) {
            let recently = playing.contains(id)
            let outputs = group.reduce(into: Set<String>()) { $0.formUnion($1.outputUIDs) }
            if !outputs.isEmpty { lastOutputs[id] = outputs }
            states.append(AudioAppState(id: id, processIDs: group.map(\.objectID), isPlaying: recently,
                                        outputUIDs: lastOutputs[id] ?? []))
            // 加工しないプロセスは、操作できるように見せない。
            if !AudioAppIdentity.isSystemCue(id), let identity = group.first?.identity, let path = identity.bundlePath,
               recently || config.setting(for: id) != nil || pinnedApps.contains(id) {
                rows.append(SoundAppRow(id: id, name: identity.name, bundlePath: path, isPlaying: recently))
            }
        }
        let known = Set(states.map(\.id))
        lastOutputs = lastOutputs.filter { known.contains($0.key) }
        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if store.apps != rows { store.apps = rows }
        scheduleIdleCheck(grace.isWaiting)

        guard processingAllowed, permission == .authorized,
              let device = AudioHAL.defaultOutputDevice, let outputUID = AudioHAL.uid(of: device) else {
            sessions = [:]
            if store.errorMessage != nil { store.errorMessage = nil }
            return
        }
        let specs = TapPlanner.plan(
            config: config,
            apps: states.sorted { $0.id < $1.id },
            defaultOutputUID: outputUID,
            defaultSubOutputUIDs: AudioHAL.subDeviceUIDs(of: device),
            availableOutputUIDs: Set(store.outputs.map(\.uid)),
            ownProcessIDs: AudioHAL.processObject(pid: getpid()).map { [$0] } ?? []
        )
        apply(specs)
    }

    @available(macOS 14.2, *)
    private func apply(_ specs: [TapSpec]) {
        let wanted = Dictionary(uniqueKeysWithValues: specs.map { ($0.key, $0) })
        // 二重に鳴らないよう、古いタップを先にすべて片付ける。
        for (key, object) in sessions {
            guard let session = object as? TapSession else { continue }
            if wanted[key]?.target != session.target || wanted[key]?.outputUID != session.outputUID || session.isStale {
                session.stop()
                sessions[key] = nil
            }
        }
        failed = failed.filter { key, failure in
            wanted[key]?.target == failure.spec.target && wanted[key]?.outputUID == failure.spec.outputUID
        }
        for spec in specs {
            if let session = sessions[spec.key] as? TapSession {
                session.update(spec.parameters)
                continue
            }
            guard failed[spec.key] == nil else { continue }
            do {
                sessions[spec.key] = try TapSession(spec: spec) { [weak self] in self?.reconcile() }
            } catch let error as TapSession.Failure {
                NSLog("音声の加工を開始できません: %@ (%d)", error.step, error.status)
                failed[spec.key] = (spec, "音声の加工を開始できませんでした（\(error.step)・\(error.status)）")
            } catch {
                failed[spec.key] = (spec, "音声の加工を開始できませんでした")
            }
        }
        let failure = specs.lazy.compactMap { self.failed[$0.key]?.message }.first
        if store.errorMessage != failure { store.errorMessage = failure }
    }

    private func scheduleIdleCheck(_ needed: Bool) {
        pendingIdleCheck?.cancel()
        pendingIdleCheck = nil
        guard needed else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        pendingIdleCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + grace.duration + 0.2, execute: work)
    }
}
