import Foundation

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
