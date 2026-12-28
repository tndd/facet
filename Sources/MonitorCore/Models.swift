import Foundation

public struct CPUCounter: Sendable {
    public let active: UInt64
    public let idle: UInt64
    public init(active: UInt64, idle: UInt64) { self.active = active; self.idle = idle }
    public func usage(since old: CPUCounter) -> Double? {
        guard active >= old.active, idle >= old.idle else { return nil }
        let a = Double(active - old.active), i = Double(idle - old.idle)
        return a + i > 0 ? a / (a + i) : nil
    }
}

public struct BatterySample: Codable, Equatable, Sendable {
    public let date: Date
    public let level: Double
    public let charging: Bool
    public let isSleep: Bool

    public init(date: Date, level: Double, charging: Bool, isSleep: Bool = false) {
        self.date = date
        self.level = level
        self.charging = charging
        self.isSleep = isSleep
    }

    enum CodingKeys: String, CodingKey {
        case date, level, charging, isSleep
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        level = try c.decode(Double.self, forKey: .level)
        charging = try c.decode(Bool.self, forKey: .charging)
        isSleep = try c.decodeIfPresent(Bool.self, forKey: .isSleep) ?? false
    }
}

public struct BatteryBucket: Equatable, Sendable {
    public let start: Date
    public let level: Double
    public let charging: Bool
    public let isSleep: Bool

    public init(start: Date, level: Double, charging: Bool, isSleep: Bool = false) {
        self.start = start
        self.level = level
        self.charging = charging
        self.isSleep = isSleep
    }
}

public struct ScreenOnHourBucket: Equatable, Sendable {
    public let hourStart: Date
    public let minutes: Double // 0...60

    public init(hourStart: Date, minutes: Double) {
        self.hourStart = hourStart
        self.minutes = minutes
    }
}

public struct BatteryReading: Sendable {
    public let level: Double
    public let charging: Bool
    public let pluggedIn: Bool
    public let timeRemainingMinutes: Int?
    public let powerWatts: Double?
    public let healthPercent: Double?
    public let nominalCapacityMah: Int?
    public let designCapacityMah: Int?
    public let nominalCapacityWh: Double?
    public let cycleCount: Int?
    public let temperatureC: Double?
    public let averageTemperatureC: Double?
    public let maxTemperatureC: Double?

    public init(
        level: Double,
        charging: Bool,
        pluggedIn: Bool,
        timeRemainingMinutes: Int? = nil,
        powerWatts: Double? = nil,
        healthPercent: Double? = nil,
        nominalCapacityMah: Int? = nil,
        designCapacityMah: Int? = nil,
        nominalCapacityWh: Double? = nil,
        cycleCount: Int? = nil,
        temperatureC: Double? = nil,
        averageTemperatureC: Double? = nil,
        maxTemperatureC: Double? = nil
    ) {
        self.level = level
        self.charging = charging
        self.pluggedIn = pluggedIn
        self.timeRemainingMinutes = timeRemainingMinutes
        self.powerWatts = powerWatts
        self.healthPercent = healthPercent
        self.nominalCapacityMah = nominalCapacityMah
        self.designCapacityMah = designCapacityMah
        self.nominalCapacityWh = nominalCapacityWh
        self.cycleCount = cycleCount
        self.temperatureC = temperatureC
        self.averageTemperatureC = averageTemperatureC
        self.maxTemperatureC = maxTemperatureC
    }
}

public struct TopMemoryProcess: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let appPath: String?
    public let bytes: UInt64

    public init(id: String, name: String, appPath: String?, bytes: UInt64) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.bytes = bytes
    }
}

public struct AppEnergyItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String
    public let displayName: String
    public let appPath: String?
    public let energyJoules: Double
    public let sharePercent: Double
    public let cpuSeconds: Double
    public let gpuJoules: Double
    /// Actual screen-on foreground duration (seconds) derived from FrontmostApp × Backlight=1.
    public let foregroundSeconds: Double
    /// Energy consumed while the display was off / sleeping (Joules).
    public let idleEnergyJoules: Double
    /// CPU execution time while the display was off / sleeping (seconds).
    public let idleCpuSeconds: Double
    /// Platform idle wakeups recorded while the display was off / sleeping.
    public let idleWakeups: Double
    public let tag: String?

    public init(
        id: String,
        bundleID: String,
        displayName: String,
        appPath: String?,
        energyJoules: Double,
        sharePercent: Double,
        cpuSeconds: Double,
        gpuJoules: Double,
        foregroundSeconds: Double = 0,
        idleEnergyJoules: Double = 0,
        idleCpuSeconds: Double = 0,
        idleWakeups: Double = 0,
        tag: String?
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.energyJoules = energyJoules
        self.sharePercent = sharePercent
        self.cpuSeconds = cpuSeconds
        self.gpuJoules = gpuJoules
        self.foregroundSeconds = foregroundSeconds
        self.idleEnergyJoules = idleEnergyJoules
        self.idleCpuSeconds = idleCpuSeconds
        self.idleWakeups = idleWakeups
        self.tag = tag
    }

    /// True when the app consumed meaningful energy while the display was off / sleeping.
    public var hasNotableIdleActivity: Bool {
        idleEnergyJoules >= 20.0 || idleCpuSeconds >= 30.0
    }
}

/// Foreground power intensity (average Watts while actively used on screen) for comparing app/browser efficiency.
public struct AppPowerRateItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String
    public let displayName: String
    public let appPath: String?
    public let foregroundSeconds: Double
    public let foregroundEnergyJoules: Double
    public let foregroundCpuSeconds: Double
    public let foregroundGpuJoules: Double
    public let isBrowser: Bool

    public init(
        id: String,
        bundleID: String,
        displayName: String,
        appPath: String?,
        foregroundSeconds: Double,
        foregroundEnergyJoules: Double,
        foregroundCpuSeconds: Double,
        foregroundGpuJoules: Double,
        isBrowser: Bool
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.foregroundSeconds = foregroundSeconds
        self.foregroundEnergyJoules = foregroundEnergyJoules
        self.foregroundCpuSeconds = foregroundCpuSeconds
        self.foregroundGpuJoules = foregroundGpuJoules
        self.isBrowser = isBrowser
    }

    /// Average SoC compute power draw (W = J/s = Wh/h) while actively in foreground.
    public var watts: Double {
        foregroundSeconds > 0 ? (foregroundEnergyJoules / foregroundSeconds) : 0
    }

    /// Average single-core-equivalent CPU load % while in foreground.
    public var cpuLoadPercent: Double {
        foregroundSeconds > 0 ? (foregroundCpuSeconds / foregroundSeconds) * 100.0 : 0
    }

    /// Estimated battery percentage drained per hour of active use attributable to this app's compute draw.
    public func batteryPercentPerHour(capacityWh: Double?) -> Double? {
        guard let cap = capacityWh, cap > 1.0, watts > 0 else { return nil }
        return (watts / cap) * 100.0
    }

    public var efficiencyBandLabel: String {
        if watts < 0.10 { return "省電力" }
        if watts < 0.25 { return "標準" }
        return "重め"
    }

    public static func isBrowserBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        let exact: Set<String> = [
            "com.apple.safari",
            "com.apple.safaritechnologypreview",
            "com.google.chrome",
            "com.google.chrome.canary",
            "com.google.chrome.beta",
            "org.chromium.chromium",
            "company.thebrowser.browser",
            "company.thebrowser.dia",
            "dev.arch.browser",
            "app.zen-browser.zen",
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
            "org.mozilla.nightly",
            "com.brave.browser",
            "com.brave.browser.beta",
            "com.brave.browser.nightly",
            "com.microsoft.edgemac",
            "com.vivaldi.vivaldi",
            "com.operasoftware.opera",
            "com.operasoftware.operagx",
            "com.kagi.kagimacos",
            "com.sigmaos.sigmaos.macos",
            "com.duckduckgo.macos.browser",
            "org.torproject.torbrowser",
            "net.imput.helium"
        ]
        if exact.contains(lower) { return true }
        return lower.contains(".browser") || lower.contains("firefox") || lower.contains("chromium")
    }
}

/// One app or background process that consumed energy while the display was off / sleeping.
public struct IdleCulpritItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String?
    public let displayName: String
    public let appPath: String?
    public let energyJoules: Double
    public let sharePercent: Double
    public let cpuSeconds: Double
    public let gpuJoules: Double
    public let idleWakeups: Double
    public let tag: String?

    public init(
        id: String,
        bundleID: String?,
        displayName: String,
        appPath: String?,
        energyJoules: Double,
        sharePercent: Double,
        cpuSeconds: Double,
        gpuJoules: Double,
        idleWakeups: Double,
        tag: String? = nil
    ) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.appPath = appPath
        self.energyJoules = energyJoules
        self.sharePercent = sharePercent
        self.cpuSeconds = cpuSeconds
        self.gpuJoules = gpuJoules
        self.idleWakeups = idleWakeups
        self.tag = tag
    }
}

/// One display-off / sleep stretch on battery (>= 30 min) with its battery drop and top culprits.
public struct IdleStretch: Identifiable, Equatable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date
    public let startPercent: Int?
    public let endPercent: Int?
    public let totalEnergyJoules: Double
    public let topCulprits: [IdleCulpritItem]
    public let sustainedDrop: Bool

    public init(
        start: Date,
        end: Date,
        startPercent: Int?,
        endPercent: Int?,
        totalEnergyJoules: Double,
        topCulprits: [IdleCulpritItem],
        sustainedDrop: Bool = false
    ) {
        self.id = "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))"
        self.start = start
        self.end = end
        self.startPercent = startPercent
        self.endPercent = endPercent
        self.totalEnergyJoules = totalEnergyJoules
        self.topCulprits = topCulprits
        self.sustainedDrop = sustainedDrop
    }

    public var durationHours: Double {
        max(0, end.timeIntervalSince(start) / 3600.0)
    }

    public var drainPercent: Int? {
        guard let s = startPercent, let e = endPercent else { return nil }
        return max(0, s - e)
    }

    public var drainPerHour: Double? {
        guard let d = drainPercent, durationHours > 0 else { return nil }
        return Double(d) / durationHours
    }

    public var energyPerHour: Double {
        durationHours > 0 ? totalEnergyJoules / durationHours : 0
    }

    public var uncertainDrop: Bool {
        guard let rate = drainPerHour, let drop = drainPercent else { return true }
        return rate > 1.2 && !DrainEvidence.elevated(hours: durationHours, drop: Double(drop), sustained: sustainedDrop)
    }

    public var isAnomalous: Bool {
        if let rate = drainPerHour, rate > 1.2, !uncertainDrop { return true }
        return totalEnergyJoules >= 80.0 || (durationHours >= 0.5 && energyPerHour >= 35.0)
    }
}

/// Automatic Powerlog-derived idle/sleep health report for the past window.
public struct IdleDrainReport: Equatable, Sendable {
    public let windowHours: Double
    /// Battery display-off stretches (>= 30 min), newest first.
    public let stretches: [IdleStretch]
    /// Aggregated culprits across battery display-off stretches in the window, sorted by energy.
    public let culprits: [IdleCulpritItem]
    public let totalIdleHours: Double
    public let totalIdleEnergyJoules: Double

    public init(
        windowHours: Double = 24.0,
        stretches: [IdleStretch] = [],
        culprits: [IdleCulpritItem] = [],
        totalIdleHours: Double = 0,
        totalIdleEnergyJoules: Double = 0
    ) {
        self.windowHours = windowHours
        self.stretches = stretches
        self.culprits = culprits
        self.totalIdleHours = totalIdleHours
        self.totalIdleEnergyJoules = totalIdleEnergyJoules
    }

    public var hasAnomaly: Bool {
        stretches.contains(where: \.isAnomalous)
            || culprits.contains(where: { $0.energyJoules >= 40.0 || $0.cpuSeconds >= 60.0 })
    }

    /// Longest battery idle stretch for calm summary display.
    public var longestStretch: IdleStretch? {
        stretches.max(by: { $0.durationHours < $1.durationHours })
    }

    /// Most concerning stretch (largest drain, breaking ties by highest idle energy).
    public var worstStretch: IdleStretch? {
        stretches.max { a, b in
            let ad = a.drainPercent ?? -1
            let bd = b.drainPercent ?? -1
            if ad != bd { return ad < bd }
            return a.totalEnergyJoules < b.totalEnergyJoules
        }
    }
}

/// Statistical analysis of active battery discharge slope (%/hr) compared against the user's own 30-day baseline.
public struct BatteryDrainSlopeStats: Equatable, Sendable {
    public enum Rating: String, Equatable, Sendable {
        case low = "省電力"
        case normal = "いつも並み"
        case elevated = "やや速め"
        case high = "いつもより速い"
    }

    /// OLS discharge slope (%/hr, positive = draining) of the latest active battery stretch (trailing ~60 min).
    public let recentRatePerHour: Double?
    public let recentStart: Date?
    public let recentEnd: Date?
    /// True when the latest active battery stretch ended within the past 30 minutes (live session).
    public let isLiveSession: Bool
    /// Personal 30-day statistical baseline from active discharge windows.
    public let baselineP25: Double?
    public let baselineMedian: Double?
    public let baselineP75: Double?
    public let baselineP90: Double?
    public let baselineWindowCount: Int
    /// Local active discharge slope (%/hr) keyed by 15-minute bucket start timestamp (Unix seconds) for hover display.
    public let localSlopeBySlot: [Int: Double]

    public init(
        recentRatePerHour: Double? = nil,
        recentStart: Date? = nil,
        recentEnd: Date? = nil,
        isLiveSession: Bool = false,
        baselineP25: Double? = nil,
        baselineMedian: Double? = nil,
        baselineP75: Double? = nil,
        baselineP90: Double? = nil,
        baselineWindowCount: Int = 0,
        localSlopeBySlot: [Int: Double] = [:]
    ) {
        self.recentRatePerHour = recentRatePerHour
        self.recentStart = recentStart
        self.recentEnd = recentEnd
        self.isLiveSession = isLiveSession
        self.baselineP25 = baselineP25
        self.baselineMedian = baselineMedian
        self.baselineP75 = baselineP75
        self.baselineP90 = baselineP90
        self.baselineWindowCount = baselineWindowCount
        self.localSlopeBySlot = localSlopeBySlot
    }

    public var rating: Rating? {
        guard let rate = recentRatePerHour else { return nil }
        if let p25 = baselineP25, let p75 = baselineP75, let p90 = baselineP90, baselineWindowCount >= 6 {
            if rate < p25 { return .low }
            if rate <= p75 { return .normal }
            if rate <= p90 { return .elevated }
            return .high
        }
        // Fallback thresholds when fewer than 6 historical windows exist
        if rate < 5.0 { return .low }
        if rate <= 9.0 { return .normal }
        if rate <= 13.0 { return .elevated }
        return .high
    }

    /// Relative difference vs personal 30-day median (e.g. +24 means 24% faster drain than usual).
    public var deltaPercentVsMedian: Int? {
        guard let rate = recentRatePerHour, let med = baselineMedian, med > 0.5 else { return nil }
        return Int((((rate - med) / med) * 100.0).rounded())
    }

    /// Looks up the local active discharge slope (%/hr) for a 15-minute bucket start date.
    public func localSlope(for bucketStart: Date) -> Double? {
        let slot = Int(floor(bucketStart.timeIntervalSince1970 / 900.0))
        return localSlopeBySlot[slot]
    }
}

public struct BatterySummary: Equatable, Sendable {
    public let lastChargedDate: Date?
    public let lastChargedPercent: Int?
    public let sleepDrainPercent: Int?
    public let sleepDurationHours: Double?
    public let sleepDrainPerHour: Double?
    public let sleepRatingLabel: String?

    public init(
        lastChargedDate: Date? = nil,
        lastChargedPercent: Int? = nil,
        sleepDrainPercent: Int? = nil,
        sleepDurationHours: Double? = nil,
        sleepDrainPerHour: Double? = nil,
        sleepRatingLabel: String? = nil
    ) {
        self.lastChargedDate = lastChargedDate
        self.lastChargedPercent = lastChargedPercent
        self.sleepDrainPercent = sleepDrainPercent
        self.sleepDurationHours = sleepDurationHours
        self.sleepDrainPerHour = sleepDrainPerHour
        self.sleepRatingLabel = sleepRatingLabel
    }
}

public struct Snapshot: Sendable {
    public var cpu: Double?
    public var cpuEfficiency: Double?
    public var cpuPerformance: Double?
    public var eCoreCount: Int = 0
    public var pCoreCount: Int = 0
    public var chipName: String = ""
    public var gpu: Double?
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    public var memoryApp: UInt64 = 0
    public var memoryWired: UInt64 = 0
    public var memoryCompressed: UInt64 = 0
    public var memorySwapUsed: UInt64 = 0
    public var memoryPressure: Int = 1 // 1 = normal, 2 = warning, 4 = critical
    public var battery: BatteryReading?
    public var date = Date()
    public init() {}
}

public enum DrainEvidence {
    /// 短い区間では単発の残量補正と継続的な低下を区別する。
    public static func sustained(_ points: [(time: Double, level: Double)]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        let drop = first.level - last.level
        guard drop > 0 else { return false }
        return points.contains {
            $0.time - first.time >= 300 && last.time - $0.time >= 300 &&
                first.level - $0.level >= drop * 0.2 && $0.level - last.level >= drop * 0.2
        }
    }

    public static func elevated(hours: Double, drop: Double, sustained: Bool, resolution: Double = 1) -> Bool {
        guard hours >= 0.5, hours >= 2 || sustained else { return false }
        return drop - resolution > 1.2 * hours
    }
}
