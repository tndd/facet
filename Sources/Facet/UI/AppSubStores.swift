import SwiftUI
import CoreGraphics
import MonitorCore

/// High-frequency (2s while visible) live hardware telemetry store.
/// Uses manual batched `objectWillChange.send()` so each sample tick triggers at most 1 SwiftUI invalidation
/// instead of 6-7 separate `@Published` updates, and skips publishing when the Settings window is closed.
@MainActor
final class LiveTelemetryStore: ObservableObject {
    private(set) var snapshot: Snapshot = Snapshot()
    private(set) var eCoreHistory: [Double] = []
    private(set) var pCoreHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var powerHistory: [Double] = []
    private(set) var topMemoryProcesses: [TopMemoryProcess] = []
    private(set) var screenOnHours: [ScreenOnHourBucket] = []
    /// Precomputed 15-minute filled battery buckets so neither SwiftUI `body` nor AppKit `draw(_:)`
    /// sorts & interpolates battery history on every render/hover frame.
    private(set) var filledBatteryBuckets: [BatteryBucket] = []

    private var lastBucketSlotKey: Int = -1
    private var lastBucketSampleCount: Int = -1
    private var lastBucketLatestDate: Date = .distantPast
    private var lastBucketLatestLevel: Double = -1

    /// Single batched update per monitor tick. When `publishToSwiftUI` is false (Settings window hidden),
    /// state stays current for the menu bar & popover without waking invisible SwiftUI panes/charts.
    func applySample(
        _ snap: Snapshot,
        appendHistories: Bool,
        publishToSwiftUI: Bool
    ) {
        if publishToSwiftUI {
            objectWillChange.send()
        }
        snapshot = snap
        if appendHistories {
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
    }

    func updateBatteryOnly(_ battery: BatteryReading, date: Date, publishToSwiftUI: Bool) {
        if publishToSwiftUI {
            objectWillChange.send()
        }
        var updated = snapshot
        updated.date = date
        updated.battery = battery
        snapshot = updated
    }

    func updateTopMemoryProcesses(_ procs: [TopMemoryProcess], publishToSwiftUI: Bool) {
        guard procs != topMemoryProcesses else { return }
        if publishToSwiftUI { objectWillChange.send() }
        topMemoryProcesses = procs
    }

    func updateScreenOnHours(_ next: [ScreenOnHourBucket], publishToSwiftUI: Bool) {
        // Avoid invalidating Swift Charts every 2s over sub-0.5 minute floating-point deltas.
        guard !Self.areScreenOnBucketsNearlyEqual(screenOnHours, next) else { return }
        if publishToSwiftUI { objectWillChange.send() }
        screenOnHours = next
    }

    private static func areScreenOnBucketsNearlyEqual(_ lhs: [ScreenOnHourBucket], _ rhs: [ScreenOnHourBucket]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if a.hourStart != b.hourStart || abs(a.minutes - b.minutes) >= 0.5 {
                return false
            }
        }
        return true
    }

    func notifyVisibleSync() {
        objectWillChange.send()
    }

    func refreshFilledBatteryBuckets(from samples: [BatterySample], now: Date, force: Bool = false, publishToSwiftUI: Bool = true) {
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
        let next = BatteryHistory.bucketsFilled(samples, now: now)
        if next != filledBatteryBuckets {
            if publishToSwiftUI { objectWillChange.send() }
            filledBatteryBuckets = next
        }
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

/// High-frequency (while touching trackpad on Keys tab) Force Touch live telemetry store.
/// Batched + quantized so touching the trackpad fires at most 1 notification per meaningful change.
@MainActor
final class TrackpadTelemetryStore: ObservableObject {
    private(set) var liveFingers: Int = 0
    private(set) var liveStage: Int = 0
    private(set) var livePressure: Double = 0

    func update(fingers: Int, stage: Int, pressure: Double) {
        let quantized = (pressure * 50.0).rounded() / 50.0
        guard fingers != liveFingers || stage != liveStage || abs(quantized - livePressure) >= 0.015 else {
            return
        }
        objectWillChange.send()
        liveFingers = fingers
        liveStage = stage
        livePressure = quantized
    }
}

/// Menu bar icon drawer state store.
@MainActor
final class DrawerStore: ObservableObject {
    private(set) var icons: [MenuIcon] = []
    private(set) var hiddenIDs: Set<CGWindowID> = []
    private(set) var isBusy: Bool = false
    @Published var statusMessage: String?

    func setBusy(_ busy: Bool) {
        guard isBusy != busy else { return }
        objectWillChange.send()
        isBusy = busy
    }

    func update(icons newIcons: [MenuIcon], hiddenIDs newHidden: Set<CGWindowID>, isBusy newBusy: Bool) {
        guard newIcons != icons || newHidden != hiddenIDs || newBusy != isBusy else { return }
        objectWillChange.send()
        icons = newIcons
        hiddenIDs = newHidden
        isBusy = newBusy
    }
}

/// Isolated launcher metadata store so clipboard copies or app index updates never invalidate `MainSettingsView`.
@MainActor
final class LauncherSettingsStore: ObservableObject {
    @Published var indexedAppCount: Int = 0
    @Published var clipboardHistoryCount: Int = 0
    @Published var hotkeyConflicts: [String] = []
}
