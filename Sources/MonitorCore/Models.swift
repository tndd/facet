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
        self.tag = tag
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
