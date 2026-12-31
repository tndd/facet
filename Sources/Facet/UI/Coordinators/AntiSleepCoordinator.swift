import AntiSleepCore
import Foundation

/// スリープ防止の実行。電源操作はすべて専用の直列キューで行い、結果だけをメインへ返す。
@MainActor
final class AntiSleepCoordinator {
    var onStateChange: ((ProtectionSwitchState) -> Void)?
    var onHelperAvailability: ((Bool) -> Void)?
    var onStatusVisualsChanged: (() -> Void)?

    private let isStaging: Bool
    private let powerQueue = DispatchQueue(label: "facet.power.serial", qos: .utility)
    private nonisolated let systemPower: SystemPower
    private nonisolated let protectionSwitch: ProtectionSwitch
    private let clamshellMonitor = ClamshellMonitor()
    private var powerTimer: Timer?
    private var lastHelperCheckDate: Date = .distantPast
    private var state = ProtectionSwitchState(enabled: false, protection: nil) {
        didSet { onStateChange?(state) }
    }
    private var helperAvailable = false {
        didSet { onHelperAvailability?(helperAvailable) }
    }

    init(isStaging: Bool) {
        self.isStaging = isStaging
        let power = SystemPower()
        systemPower = power
        protectionSwitch = ProtectionSwitch { ProtectionSession(backend: power) }
    }

    func refreshHelperAvailability(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastHelperCheckDate) >= 60.0 else { return }
        lastHelperCheckDate = now
        powerQueue.async { [weak self] in
            let available = PowerHelper.availablePath(force: force) != nil
            DispatchQueue.main.async {
                self?.helperAvailable = available
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        if isStaging {
            // Visual simulation only in staging preview so production power assertions are never touched
            let mockProtection = enabled
                ? ProtectionStatus(
                    idleProtected: true,
                    lidProtected: helperAvailable,
                    detail: "プレビュー表示中（本番のスリープ設定には影響しません）"
                )
                : nil
            state = ProtectionSwitchState(enabled: enabled, protection: mockProtection)
            onStatusVisualsChanged?()
            return
        }
        powerQueue.async { [weak self] in
            guard let self else { return }
            let next = self.protectionSwitch.setEnabled(enabled)
            let helperOK = PowerHelper.availablePath(force: false) != nil
            DispatchQueue.main.async {
                self.state = next
                self.helperAvailable = helperOK
                self.lastHelperCheckDate = Date()
                self.updatePowerTimer()
                self.onStatusVisualsChanged?()
            }
        }
    }

    /// 監視タイマーを止める。保護の解除は `shutdown()` で行う。
    func stopMonitoring() {
        powerTimer?.invalidate()
        powerTimer = nil
        clamshellMonitor.stop()
    }

    func shutdown() async {
        await withCheckedContinuation { cont in
            powerQueue.async { [weak self] in
                _ = self?.protectionSwitch.shutdown()
                cont.resume()
            }
        }
    }

    private func updatePowerTimer() {
        guard !isStaging && state.enabled else {
            stopMonitoring()
            return
        }
        if powerTimer == nil {
            // IORegistry reads + ClamshellMonitor handle lid transitions immediately;
            // keep only a relaxed 30s safety check to self-heal external pmset changes.
            let timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.reconcile()
                }
            }
            timer.tolerance = 10.0
            powerTimer = timer
        }
        clamshellMonitor.start { [weak self] _ in
            self?.reconcile()
        }
    }

    private func reconcile() {
        powerQueue.async { [weak self] in
            guard let self else { return }
            guard self.protectionSwitch.enabled else { return }
            let next = self.protectionSwitch.reconcile()
            DispatchQueue.main.async {
                guard next != self.state else { return }
                self.state = next
                self.onStatusVisualsChanged?()
            }
        }
    }
}
