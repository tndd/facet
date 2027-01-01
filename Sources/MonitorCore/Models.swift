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
