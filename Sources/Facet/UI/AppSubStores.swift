import SwiftUI
import CoreGraphics
import MonitorCore

/// High-frequency (2s while visible) live hardware telemetry store.
/// Isolated from `AppState` so settings panes never re-render on 2-second sampling ticks.
@MainActor
final class LiveTelemetryStore: ObservableObject {
    @Published var snapshot: Snapshot = Snapshot()
    @Published var eCoreHistory: [Double] = []
    @Published var pCoreHistory: [Double] = []
    @Published var gpuHistory: [Double] = []
    @Published var powerHistory: [Double] = []
    @Published var topMemoryProcesses: [TopMemoryProcess] = []
    @Published var screenOnHours: [ScreenOnHourBucket] = []
    /// Precomputed 15-minute filled battery buckets so neither SwiftUI `body` nor AppKit `draw(_:)`
    /// sorts & interpolates battery history on every render/hover frame.
    @Published private(set) var filledBatteryBuckets: [BatteryBucket] = []

    private var lastBucketSlotKey: Int = -1
    private var lastBucketSampleCount: Int = -1
    private var lastBucketLatestDate: Date = .distantPast
    private var lastBucketLatestLevel: Double = -1

    func appendPulseHistories(from snap: Snapshot) {
        let maxPts = 22
        if let e = snap.cpuEfficiency ?? snap.cpu {
            eCoreHistory.append(e)
            if eCoreHistory.count > maxPts { eCoreHistory.removeFirst(eCoreHistory.count - maxPts) }
        }
        if let p = snap.cpuPerformance ?? snap.cpu {
            pCoreHistory.append(p)
            if pCoreHistory.count > maxPts { pCoreHistory.removeFirst(pCoreHistory.count - maxPts) }
        }
        if let g = snap.gpu {
            gpuHistory.append(g)
            if gpuHistory.count > maxPts { gpuHistory.removeFirst(gpuHistory.count - maxPts) }
        }
        if let w = snap.battery?.powerWatts {
            powerHistory.append(w)
            if powerHistory.count > maxPts { powerHistory.removeFirst(powerHistory.count - maxPts) }
        }
    }

    func refreshFilledBatteryBuckets(from samples: [BatterySample], now: Date, force: Bool = false) {
        let slotKey = Int(floor(now.timeIntervalSince1970 / 900.0))
        let latest = samples.last
        let latestDate = latest?.date ?? .distantPast
        let latestLevel = latest?.level ?? -1
        if !force,
           slotKey == lastBucketSlotKey,
           samples.count == lastBucketSampleCount,
           latestDate == lastBucketLatestDate,
           latestLevel == lastBucketLatestLevel {
            return
        }
        lastBucketSlotKey = slotKey
        lastBucketSampleCount = samples.count
        lastBucketLatestDate = latestDate
        lastBucketLatestLevel = latestLevel
        filledBatteryBuckets = BatteryHistory.bucketsFilled(samples, now: now)
    }
}

/// Low-frequency (60s / on-demand) Powerlog & sleep diagnostics store.
@MainActor
final class PowerAnalyticsStore: ObservableObject {
    @Published var batterySummary: BatterySummary = BatterySummary()
    @Published var batterySlopeStats: BatteryDrainSlopeStats = BatteryDrainSlopeStats()
    @Published var appEnergyItems: [AppEnergyItem] = []
    @Published var appPowerRates: [AppPowerRateItem] = []
    @Published var idleDrainReport: IdleDrainReport = IdleDrainReport()
    @Published var batteryIdleReport: IdleDrainReport = IdleDrainReport()
    @Published var sleepPreventers: [SleepPreventer] = []
    @Published var sleepDiagnosis: SleepLogSummary?
    @Published var sleepDiagnosisRunning: Bool = false
    @Published var energyWindowHours: Double = 24.0 {
        didSet {
            if energyWindowHours != oldValue {
                onEnergyWindowChanged?(energyWindowHours)
            }
        }
    }

    var onEnergyWindowChanged: ((Double) -> Void)?
}

/// High-frequency (60Hz+ while touching trackpad on Keys tab) Force Touch live telemetry store.
/// Isolated so touching the trackpad only redraws the trackpad preview widget.
@MainActor
final class TrackpadTelemetryStore: ObservableObject {
    @Published var liveFingers: Int = 0
    @Published var liveStage: Int = 0
    @Published var livePressure: Double = 0
}

/// Menu bar icon drawer state store.
@MainActor
final class DrawerStore: ObservableObject {
    @Published var icons: [MenuIcon] = []
    @Published var hiddenIDs: Set<CGWindowID> = []
    @Published var isBusy: Bool = false
    @Published var statusMessage: String?
}
