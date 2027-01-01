import CoreGraphics
import FacetCore
import Foundation
import MonitorCore

/// ハードウェアの定期サンプリング、Powerlog の集計、画面点灯時間、スリープ診断を受け持つ。
@MainActor
final class TelemetryCoordinator {
    /// サンプリング頻度と公開先を決める、アプリ側の現在の状態。
    struct Context {
        var settingsVisible = false
        var popoverVisible = false
        var selectedTab: SettingsTab = .dashboard
        var menuBarMode: MenuBarMode = .singleIcon
        var policy = ServicePolicy()
    }

    typealias PowerlogRead = @Sendable (_ includeBatteryBackfill: Bool, _ energyHours: Double, _ now: Date) -> PowerlogReader.DashboardSnapshot

    let telemetry = LiveTelemetryStore()
    let analytics = PowerAnalyticsStore()

    var context: () -> Context = { Context() }
    var onTick: (() -> Void)?
    var onStatusVisualsChanged: (() -> Void)?

    private let batteryHistory: BatteryHistory
    private nonisolated let sampler = Sampler()
    private let samplerQueue = DispatchQueue(label: "facet.monitor.sampler", qos: .utility)
    /// 集計は数秒かかることがあるため、`samplerQueue` に載せて 2 秒ごとの計測を待たせない。
    private let powerlogQueue = DispatchQueue(label: "facet.monitor.powerlog", qos: .utility)
    private let readPowerlog: PowerlogRead
    private let sleepDiagQueue = DispatchQueue(label: "facet.monitor.sleepDiag", qos: .background)
    private var monitorTimer: Timer?
    private var monitorInterval: TimeInterval = 0
    private var lastPowerlogFetch: Date = .distantPast
    private var lastTopMemFetch: Date = .distantPast
    private var cachedLastCharged: (date: Date, percent: Int)?
    private var powerlogScreenOnMap: [Int: Double] = [:] // hourKey -> minutes
    private var liveScreenOnMap: [Int: Double] = [:]     // hourKey -> minutes
    private var lastScreenOnTick: Date?
    private var sampleTickCounter: Int = 0

    init(batteryHistoryURL: URL, readPowerlog: @escaping PowerlogRead = TelemetryCoordinator.readSystemPowerlog) {
        self.readPowerlog = readPowerlog
        batteryHistory = BatteryHistory(url: batteryHistoryURL)
        telemetry.refreshFilledBatteryBuckets(from: batteryHistory.samples, now: Date(), force: true)
        analytics.onEnergyWindowChanged = { [weak self] _ in
            self?.refreshPowerlogData(includeBatteryBackfill: false)
        }
    }

    private var isPaused: Bool { context().policy.paused }

    func flush() {
        batteryHistory.flush()
    }

    func stop() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        flush()
    }

    // MARK: - Visibility

    func settingsBecameVisible() {
        let context = context()
        telemetry.notifyVisibleSync()
        if context.selectedTab == .performance || context.selectedTab == .battery {
            sampleOnce()
            refreshHeavyDashboardData(forcePowerlog: Date().timeIntervalSince(lastPowerlogFetch) > 45)
        }
    }

    func popoverBecameVisible() {
        sampleOnce()
        if Date().timeIntervalSince(lastPowerlogFetch) > 120 {
            refreshPowerlogData(includeBatteryBackfill: true)
        }
    }

    // MARK: - Monitoring & Energy-Saving Cadence

    func updateSamplingCadence() {
        let context = context()
        guard let cadence = context.policy.cadence(
            live: (context.settingsVisible && context.selectedTab == .performance) || context.popoverVisible,
            expanded: context.menuBarMode == .expanded,
            battery: context.settingsVisible && context.selectedTab == .battery,
            idle: context.menuBarMode == .expanded && UserIdle.isIdle
        ) else {
            monitorTimer?.invalidate()
            monitorTimer = nil
            monitorInterval = 0
            return
        }
        let desired = cadence.seconds
        guard abs(desired - monitorInterval) > 0.1 || monitorTimer == nil else { return }

        monitorTimer?.invalidate()
        monitorInterval = desired
        let timer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onMonitorTick()
            }
        }
        // Allow macOS timer coalescing to save significant wakeups & energy
        timer.tolerance = cadence.tolerance
        monitorTimer = timer
    }

    private func onMonitorTick() {
        let context = context()
        guard !context.policy.paused else { return }
        // 無操作になったら間隔を延ばし、操作が戻ったら次の更新で元へ戻す。
        updateSamplingCadence()
        sampleTickCounter += 1
        onTick?()

        let needsLiveMetrics = context.settingsVisible || context.popoverVisible || context.menuBarMode == .expanded
        if !needsLiveMetrics {
            // In pure background idle (5-min cadence), skip unused CPU/GPU/Memory IOKit reads
            // and record only the battery level for continuous 24h history.
            sampleBatteryOnly()
            return
        }

        let needsBattery = context.settingsVisible || context.popoverVisible || (sampleTickCounter % 12 == 0)
        sampleOnce(includeBattery: needsBattery)

        if context.settingsVisible && (context.selectedTab == .performance || context.selectedTab == .battery) {
            if context.selectedTab == .performance && Date().timeIntervalSince(lastTopMemFetch) >= 4.0 {
                refreshTopMemoryProcesses()
            }
            if Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
                refreshPowerlogData(includeBatteryBackfill: true)
            }
        }
    }

    /// Lightweight background-only battery sample (no CPU/GPU/Memory/IOAccelerator reads).
    private func sampleBatteryOnly() {
        guard !isPaused else { return }
        samplerQueue.async { [weak self] in
            guard let self, let b = Sampler.battery() else { return }
            let now = Date()
            DispatchQueue.main.async {
                self.telemetry.updateBatteryOnly(b, date: now, publishToSwiftUI: self.context().settingsVisible)
                self.batteryHistory.record(BatterySample(date: now, level: b.level, charging: b.charging, isSleep: false))
                self.telemetry.refreshFilledBatteryBuckets(
                    from: self.batteryHistory.samples,
                    now: now,
                    publishToSwiftUI: self.context().settingsVisible
                )
            }
        }
    }

    func refreshHeavyDashboardData(forcePowerlog: Bool) {
        guard !isPaused else { return }
        refreshTopMemoryProcesses()
        refreshSleepPreventers()
        if forcePowerlog || analytics.appEnergyItems.isEmpty || Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
            refreshPowerlogData(includeBatteryBackfill: true)
        }
    }

    /// `pmset -g assertions` is cheap, so actionable sleep preventers ride the regular refresh.
    private func refreshSleepPreventers() {
        sleepDiagQueue.async { [weak self] in
            let preventers = SleepDiagnostics.readActionablePreventers()
            DispatchQueue.main.async {
                self?.analytics.sleepPreventers = preventers
            }
        }
    }

    /// `pmset -g log` is tens of MB, so run it on a dedicated background queue that never blocks 2s live sampling.
    func runSleepDiagnosis() {
        guard !analytics.sleepDiagnosisRunning else { return }
        analytics.sleepDiagnosisRunning = true
        sleepDiagQueue.async { [weak self] in
            let summary = SleepDiagnostics.readLogSummary(now: Date(), hours: 7 * 24)
            DispatchQueue.main.async {
                guard let self else { return }
                self.analytics.sleepDiagnosis = summary
                self.analytics.sleepDiagnosisRunning = false
            }
        }
    }

    func sampleOnce(includeBattery: Bool = true) {
        guard !isPaused else { return }
        let current = context()
        let shouldNotifyVisuals = current.popoverVisible || current.menuBarMode == .expanded
        samplerQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.sampler.sample(includeBattery: includeBattery)
            DispatchQueue.main.async {
                var merged = snap
                if !includeBattery {
                    merged.battery = self.telemetry.snapshot.battery
                }
                let latest = self.context()
                let publishUI = latest.settingsVisible
                let appendHist = publishUI && latest.selectedTab == .performance
                self.telemetry.applySample(merged, appendHistories: appendHist, publishToSwiftUI: publishUI)
                self.trackLiveScreenOn(now: merged.date, publishToSwiftUI: publishUI)
                if includeBattery, let b = merged.battery {
                    self.batteryHistory.record(BatterySample(date: merged.date, level: b.level, charging: b.charging, isSleep: false))
                    self.telemetry.refreshFilledBatteryBuckets(
                        from: self.batteryHistory.samples,
                        now: merged.date,
                        publishToSwiftUI: publishUI
                    )
                }
                if shouldNotifyVisuals {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    /// Lightweight live screen-on accumulator so the current (WAL-unflushed) hour bar updates smoothly in real time.
    private func trackLiveScreenOn(now: Date, publishToSwiftUI: Bool) {
        defer { lastScreenOnTick = now }
        guard let prev = lastScreenOnTick else { return }
        let dt = now.timeIntervalSince(prev)
        // Ignore sleep jumps (> 90s gap) or clock glitches
        guard dt > 0, dt <= 90 else { return }
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }

        let hourKey = Int(floor(now.timeIntervalSince1970 / 3600.0))
        let prevMins = liveScreenOnMap[hourKey] ?? 0
        // Estimate elapsed minutes in the current hour conservatively: accumulate actual awake deltas
        let updated = min(60.0, prevMins + dt / 60.0)
        liveScreenOnMap[hourKey] = updated

        // Prune older than 26h
        let minKey = hourKey - 26
        liveScreenOnMap = liveScreenOnMap.filter { $0.key >= minKey }
        rebuildScreenOnHours(now: now, publishToSwiftUI: publishToSwiftUI)
    }

    private func rebuildScreenOnHours(now: Date, publishToSwiftUI: Bool) {
        let curKey = Int(floor(now.timeIntervalSince1970 / 3600.0))
        let minKey = curKey - 25
        var combined: [Int: Double] = [:]
        for (k, v) in powerlogScreenOnMap where k >= minKey && k <= curKey {
            combined[k] = v
        }
        for (k, v) in liveScreenOnMap where k >= minKey && k <= curKey {
            // Take the larger of Powerlog vs live-tracked minutes instead of summing both
            // so hours already flushed to Powerlog are never double-counted.
            let base = combined[k] ?? 0
            combined[k] = min(60.0, max(base, v))
        }
        let buckets = combined
            .sorted { $0.key < $1.key }
            .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
        telemetry.updateScreenOnHours(buckets, publishToSwiftUI: publishToSwiftUI)
    }

    private func refreshTopMemoryProcesses() {
        lastTopMemFetch = Date()
        samplerQueue.async { [weak self] in
            let procs = Sampler.topMemoryProcesses(limit: 4)
            DispatchQueue.main.async {
                guard let self else { return }
                self.telemetry.updateTopMemoryProcesses(procs, publishToSwiftUI: self.context().settingsVisible)
            }
        }
    }

    func refreshPowerlogData(includeBatteryBackfill: Bool) {
        guard !isPaused else { return }
        lastPowerlogFetch = Date()
        let hours = analytics.energyWindowHours
        powerlogQueue.async { [weak self, readPowerlog] in
            let pl = readPowerlog(includeBatteryBackfill, hours, Date())

            DispatchQueue.main.async {
                guard let self else { return }
                // 集計中にも計測が記録されるので、読み始めの時刻で区切ると新しい記録を捨ててしまう。
                let now = Date()
                if let backfill = pl.battery {
                    self.batteryHistory.mergeBackfill(backfill.samples, now: now)
                    self.telemetry.refreshFilledBatteryBuckets(
                        from: self.batteryHistory.samples,
                        now: now,
                        force: true,
                        publishToSwiftUI: self.context().settingsVisible
                    )
                    if let d = backfill.lastChargedDate, let p = backfill.lastChargedPercent {
                        self.cachedLastCharged = (d, p)
                    }
                    self.analytics.batterySummary = BatteryHistory.summarize(
                        self.batteryHistory.samples,
                        lastChargedDate: self.cachedLastCharged?.date,
                        lastChargedPercent: self.cachedLastCharged?.percent,
                        now: now
                    )
                    var map: [Int: Double] = [:]
                    for h in backfill.screenOnHours {
                        let k = Int(floor(h.hourStart.timeIntervalSince1970 / 3600.0))
                        map[k] = h.minutes
                    }
                    self.powerlogScreenOnMap = map
                    self.rebuildScreenOnHours(now: now, publishToSwiftUI: self.context().settingsVisible)
                }
                if let slope = pl.slopeStats {
                    self.analytics.batterySlopeStats = slope
                }
                self.analytics.appEnergyItems = pl.energy.items
                self.analytics.appPowerRates = pl.powerRates
                self.analytics.idleDrainReport = pl.idleReport
                self.analytics.batteryIdleReport = pl.batteryIdleReport
                if self.context().popoverVisible {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    private nonisolated static let readSystemPowerlog: PowerlogRead = { includeBatteryBackfill, energyHours, now in
        PowerlogReader.readDashboardSnapshot(
            includeBatteryBackfill: includeBatteryBackfill,
            energyHours: energyHours,
            limit: 8,
            now: now
        ) { bundleID in
            AppDisplayNameResolver.resolve(forBundleID: bundleID)
        }
    }
}
