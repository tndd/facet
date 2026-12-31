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
    private var processListeners: [AudioObjectID: AudioPropertyListener] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var pendingIdleCheck: DispatchWorkItem?
    /// 曲間などの短い無音でタップを作り直さないための猶予。
    private static let idleGrace: TimeInterval = 5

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
    }

    func apply(_ config: SoundConfig) {
        guard config != self.config else { return }
        self.config = config
        reconcile()
    }

    /// 画面を開くときに、通知の来ない許可の状態を確認し直す。
    func refresh() {
        readMasterVolume()
        reconcile()
    }

    /// スリープ復帰後は装置が作り直されていることがある。
    func restart() {
        sessions = [:]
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

    private func reconcile() {
        guard running else { return }
        let permission = AudioCapturePermission.status
        if store.permission != permission { store.permission = permission }
        guard #available(macOS 14.2, *), config.enabled else {
            sessions = [:]
            processListeners = [:]
            if !store.apps.isEmpty { store.apps = [] }
            return
        }

        let processes = catalog.processes()
        let objectIDs = Set(processes.map(\.objectID))
        processListeners = processListeners.filter { objectIDs.contains($0.key) }
        for id in objectIDs where processListeners[id] == nil {
            processListeners[id] = AudioPropertyListener(id, kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.reconcile() }
        }

        let now = Date()
        var idleSoon = false
        var states: [AudioAppState] = []
        var rows: [SoundAppRow] = []
        for (id, group) in Dictionary(grouping: processes, by: \.identity.id) {
            let runningNow = group.contains(where: \.isRunningOutput)
            if runningNow { lastPlayed[id] = now }
            let recently = lastPlayed[id].map { now.timeIntervalSince($0) < Self.idleGrace } ?? false
            if recently && !runningNow { idleSoon = true }
            states.append(AudioAppState(id: id, processIDs: group.map(\.objectID), isPlaying: recently))
            if let identity = group.first?.identity, let path = identity.bundlePath,
               recently || config.setting(for: id) != nil {
                rows.append(SoundAppRow(id: id, name: identity.name, bundlePath: path, isPlaying: recently))
            }
        }
        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if store.apps != rows { store.apps = rows }
        scheduleIdleCheck(idleSoon)

        guard processingAllowed, permission == .authorized,
              let device = AudioHAL.defaultOutputDevice, let outputUID = AudioHAL.uid(of: device) else {
            sessions = [:]
            return
        }
        let specs = TapPlanner.plan(
            config: config,
            apps: states.sorted { $0.id < $1.id },
            defaultOutputUID: outputUID,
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
            if wanted[key]?.target != session.target || wanted[key]?.outputUID != session.outputUID {
                session.stop()
                sessions[key] = nil
            }
        }
        var failure: String?
        for spec in specs {
            if let session = sessions[spec.key] as? TapSession {
                session.update(spec.parameters)
                continue
            }
            do {
                sessions[spec.key] = try TapSession(spec: spec)
            } catch let error as TapSession.Failure {
                NSLog("音声の加工を開始できません: %@ (%d)", error.step, error.status)
                failure = "音声の加工を開始できませんでした（\(error.step)・\(error.status)）"
            } catch {
                failure = "音声の加工を開始できませんでした"
            }
        }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace + 0.2, execute: work)
    }
}
