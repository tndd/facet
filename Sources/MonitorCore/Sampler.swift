import Foundation
import CMetrics
import IOKit
import IOKit.ps

public final class Sampler {
    private var previousCPU: CPUCounter?
    private var previousECPU: CPUCounter?
    private var previousPCPU: CPUCounter?
    private let cachedChipName: String

    public init() {
        self.cachedChipName = Self.readChipName()
    }

    public func sample(includeBattery: Bool = true) -> Snapshot {
        var out = Snapshot()
        out.chipName = cachedChipName

        let cpu = mp_cpu()
        if cpu.valid != 0 {
            let current = CPUCounter(active: cpu.active, idle: cpu.idle)
            out.cpu = previousCPU.flatMap { current.usage(since: $0) }
            previousCPU = current

            out.eCoreCount = Int(cpu.eCoreCount)
            out.pCoreCount = Int(cpu.pCoreCount)

            if cpu.eCoreCount > 0 && cpu.pCoreCount > 0 {
                let curE = CPUCounter(active: cpu.eActive, idle: cpu.eIdle)
                let curP = CPUCounter(active: cpu.pActive, idle: cpu.pIdle)
                out.cpuEfficiency = previousECPU.flatMap { curE.usage(since: $0) }
                out.cpuPerformance = previousPCPU.flatMap { curP.usage(since: $0) }
                previousECPU = curE
                previousPCPU = curP
            } else {
                out.cpuPerformance = out.cpu
            }
        }

        let memory = mp_memory()
        if memory.valid != 0 {
            out.memoryUsed = memory.used
            out.memoryTotal = memory.total
            out.memoryApp = memory.appBytes
            out.memoryWired = memory.wiredBytes
            out.memoryCompressed = memory.compressedBytes
            out.memorySwapUsed = memory.swapUsedBytes
            out.memoryPressure = Int(memory.pressureLevel)
        }

        out.gpu = Self.gpuUsage()
        if includeBattery {
            out.battery = Self.battery()
        }
        return out
    }

    public static func readChipName() -> String {
        var size: Int = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else {
            return "Apple Silicon"
        }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else {
            return "Apple Silicon"
        }
        let raw = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Apple Silicon" : raw
    }

    public static func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var values: [Double] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let unmanaged = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0),
                  let stats = unmanaged.takeRetainedValue() as? [String: Any],
                  let number = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber else { continue }
            let percent = number.doubleValue
            if percent.isFinite && (0...100).contains(percent) { values.append(percent / 100) }
        }
        return values.max()
    }

    /// Reads top memory consumers grouped cleanly by owning `.app` bundle (so browser/editor helper processes roll up into their parent app).
    public static func topMemoryProcesses(limit: Int = 4) -> [TopMemoryProcess] {
        let maxRaw = 96
        var raw = [MPProcessMem](repeating: MPProcessMem(), count: maxRaw)
        let count = Int(mp_top_memory_processes(&raw, Int32(maxRaw)))
        guard count > 0 else { return [] }

        struct Agg {
            var name: String
            var appPath: String?
            var bytes: UInt64
        }
        var grouped: [String: Agg] = [:]

        for i in 0..<count {
            let item = raw[i]
            let procName = withUnsafePointer(to: item.name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }
            let procPath = withUnsafePointer(to: item.path) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
            }

            let key: String
            let displayName: String
            let appBundlePath: String?

            if let appRange = procPath.range(of: ".app/") {
                let outerApp = String(procPath[..<appRange.upperBound].dropLast())
                key = outerApp
                displayName = URL(fileURLWithPath: outerApp).deletingPathExtension().lastPathComponent
                appBundlePath = outerApp
            } else {
                let clean = procName.isEmpty ? URL(fileURLWithPath: procPath).lastPathComponent : procName
                guard !clean.isEmpty else { continue }
                key = "proc:\(clean)"
                displayName = clean
                appBundlePath = nil
            }

            if var existing = grouped[key] {
                existing.bytes += item.physFootprint
                grouped[key] = existing
            } else {
                grouped[key] = Agg(name: displayName, appPath: appBundlePath, bytes: item.physFootprint)
            }
        }

        return grouped
            .map { TopMemoryProcess(id: $0.key, name: $0.value.name, appPath: $0.value.appPath, bytes: $0.value.bytes) }
            .sorted { $0.bytes > $1.bytes }
            .prefix(limit)
            .map { $0 }
    }

    public static func battery() -> BatteryReading? {
        // Prefer single AppleSmartBattery IOKit read (contains all battery + telemetry properties);
        // fall back to IOPSCopyPowerSourcesInfo only if AppleSmartBattery is unavailable.
        if let smart = readSmartBattery(), let level = smart.level {
            return BatteryReading(
                level: level,
                charging: smart.charging,
                pluggedIn: smart.pluggedIn,
                timeRemainingMinutes: smart.timeRemainingMinutes,
                powerWatts: smart.powerWatts,
                healthPercent: smart.healthPercent,
                nominalCapacityMah: smart.nominalCapacityMah,
                designCapacityMah: smart.designCapacityMah,
                nominalCapacityWh: smart.nominalCapacityWh,
                cycleCount: smart.cycleCount,
                temperatureC: smart.temperatureC,
                averageTemperatureC: smart.averageTemperatureC,
                maxTemperatureC: smart.maxTemperatureC
            )
        }

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let current = description[kIOPSCurrentCapacityKey] as? NSNumber,
                      let maximum = description[kIOPSMaxCapacityKey] as? NSNumber,
                      maximum.doubleValue > 0 else { continue }
                let level = min(1, max(0, current.doubleValue / maximum.doubleValue))
                let charging = description[kIOPSIsChargingKey] as? Bool ?? false
                let pluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
                let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
                let timeRem = (description[timeKey] as? NSNumber)?.intValue
                let validTime = timeRem.flatMap { ($0 > 0 && $0 < 3000) ? $0 : nil }
                return BatteryReading(
                    level: level,
                    charging: charging,
                    pluggedIn: pluggedIn,
                    timeRemainingMinutes: validTime
                )
            }
        }
        return nil
    }

    private struct SmartBatteryDetails {
        var level: Double?
        var charging: Bool
        var pluggedIn: Bool
        var timeRemainingMinutes: Int?
        var powerWatts: Double?
        var healthPercent: Double?
        var nominalCapacityMah: Int?
        var designCapacityMah: Int?
        var nominalCapacityWh: Double?
        var cycleCount: Int?
        var temperatureC: Double?
        var averageTemperatureC: Double?
        var maxTemperatureC: Double?
    }

    private struct SlowBatteryMeta {
        var fetchedAtUptime: TimeInterval
        var design: Int?
        var nominal: Int?
        var nominalWh: Double?
        var healthPct: Double?
        var cycles: Int?
        var avgTempC: Double?
        var maxTempC: Double?
    }

    private static let slowMetaLock = NSLock()
    private static var cachedSlowMeta: SlowBatteryMeta?

    private static func readProperty(_ service: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func readSmartBattery() -> SmartBatteryDetails? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        if let installed = readProperty(service, "BatteryInstalled") as? Bool, !installed {
            return nil
        }

        let isCharging = readProperty(service, "IsCharging") as? Bool ?? false
        let external = readProperty(service, "ExternalConnected") as? Bool ?? false

        var level: Double?
        if let cur = (readProperty(service, "CurrentCapacity") as? NSNumber)?.doubleValue,
           let maxCap = (readProperty(service, "MaxCapacity") as? NSNumber)?.doubleValue,
           maxCap > 0 {
            level = min(1, max(0, cur / maxCap))
        }

        // Cache slow-changing battery health/lifetime metadata for 120s using monotonic uptime
        // instead of wall-clock Date so clock steps never stall refreshes.
        let nowUptime = ProcessInfo.processInfo.systemUptime
        slowMetaLock.lock()
        let cached = cachedSlowMeta
        slowMetaLock.unlock()

        let meta: SlowBatteryMeta
        if let cached, (nowUptime - cached.fetchedAtUptime) < 120.0 {
            meta = cached
        } else {
            let design = (readProperty(service, "DesignCapacity") as? NSNumber)?.intValue
            let nominal = (readProperty(service, "NominalChargeCapacity") as? NSNumber)?.intValue
                ?? (readProperty(service, "AppleRawMaxCapacity") as? NSNumber)?.intValue
            let cycles = (readProperty(service, "CycleCount") as? NSNumber)?.intValue

            let bdata = readProperty(service, "BatteryData") as? [String: Any]
            var cellCount = 3
            if let cellVoltages = bdata?["CellVoltage"] as? [NSNumber], !cellVoltages.isEmpty {
                let activeCells = cellVoltages.filter { $0.doubleValue > 1000 }.count
                if activeCells >= 1 && activeCells <= 8 {
                    cellCount = activeCells
                }
            }
            // Use nominal cell voltage (3.8V × cellCount) rather than instantaneous pack voltage
            // so nominalCapacityWh never drifts >20% across charge/discharge states.
            let nominalPackVolts = Double(cellCount) * 3.8
            let nominalWh: Double? = nominal.flatMap { $0 > 0 ? (Double($0) / 1000.0) * nominalPackVolts : nil }
            let healthPct: Double? = (nominal != nil && design != nil && design! > 0)
                ? min(100.0, max(0.0, (Double(nominal!) / Double(design!)) * 100.0))
                : nil

            var avgTempC: Double?
            var maxTempC: Double?
            if let lifetime = bdata?["LifetimeData"] as? [String: Any] {
                if let rawAvg = (lifetime["AverageTemperature"] as? NSNumber)?.doubleValue, rawAvg > 0 {
                    avgTempC = rawAvg > 100 ? rawAvg / 10.0 : rawAvg
                }
                if let rawMax = (lifetime["MaximumTemperature"] as? NSNumber)?.doubleValue, rawMax > 0 {
                    maxTempC = rawMax > 100 ? rawMax / 10.0 : rawMax
                }
            }

            let fresh = SlowBatteryMeta(
                fetchedAtUptime: nowUptime,
                design: design,
                nominal: nominal,
                nominalWh: nominalWh,
                healthPct: healthPct,
                cycles: cycles,
                avgTempC: avgTempC,
                maxTempC: maxTempC
            )
            slowMetaLock.lock()
            cachedSlowMeta = fresh
            slowMetaLock.unlock()
            meta = fresh
        }

        var tempC: Double?
        if let rawTemp = (readProperty(service, "Temperature") as? NSNumber)?.doubleValue, rawTemp > 500, rawTemp < 10000 {
            tempC = rawTemp / 100.0
        }

        var watts: Double?
        // Prefer Apple Silicon `PowerTelemetryData["SystemLoad"]` (mW): gives true system consumption
        // even when plugged into AC or held at a charge limit (e.g. AlDente) where battery current is 0 mA.
        if let telemetry = readProperty(service, "PowerTelemetryData") as? [String: Any],
           let sysLoadMw = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue,
           sysLoadMw.isFinite, sysLoadMw >= 50.0, sysLoadMw < 200_000.0 {
            watts = sysLoadMw / 1000.0
        } else if let mv = (readProperty(service, "Voltage") as? NSNumber)?.doubleValue,
                  let ampNum = readProperty(service, "InstantAmperage") as? NSNumber {
            let signedMa = Int64(bitPattern: ampNum.uint64Value)
            let w = abs(mv * Double(signedMa)) / 1_000_000.0
            if w.isFinite && w >= 0.05 && w < 200.0 {
                watts = w
            }
        }

        func validMinutes(_ key: String) -> Int? {
            guard let v = (readProperty(service, key) as? NSNumber)?.intValue,
                  v > 0, v < 3000 else { return nil }
            return v
        }
        let timeRem: Int?
        if isCharging {
            timeRem = validMinutes("AvgTimeToFull") ?? validMinutes("TimeRemaining")
        } else if !external {
            timeRem = validMinutes("AvgTimeToEmpty") ?? validMinutes("TimeRemaining")
        } else {
            // Connected to AC and not actively charging (full or charge-limited): no ETA.
            timeRem = nil
        }

        return SmartBatteryDetails(
            level: level,
            charging: isCharging,
            pluggedIn: external,
            timeRemainingMinutes: timeRem,
            powerWatts: watts,
            healthPercent: meta.healthPct,
            nominalCapacityMah: meta.nominal,
            designCapacityMah: meta.design,
            nominalCapacityWh: meta.nominalWh,
            cycleCount: meta.cycles,
            temperatureC: tempC,
            averageTemperatureC: meta.avgTempC,
            maxTemperatureC: meta.maxTempC
        )
    }
}
