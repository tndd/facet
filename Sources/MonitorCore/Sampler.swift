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
        // Basic IOPS reading (fast & standard)
        var baseLevel: Double?
        var baseCharging = false
        var basePluggedIn = false
        var baseTimeRemaining: Int?

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let current = description[kIOPSCurrentCapacityKey] as? NSNumber,
                      let maximum = description[kIOPSMaxCapacityKey] as? NSNumber,
                      maximum.doubleValue > 0 else { continue }
                baseLevel = min(1, max(0, current.doubleValue / maximum.doubleValue))
                baseCharging = description[kIOPSIsChargingKey] as? Bool ?? false
                basePluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
                let timeKey = baseCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
                if let mins = (description[timeKey] as? NSNumber)?.intValue, mins > 0, mins < 3000 {
                    baseTimeRemaining = mins
                }
                break
            }
        }

        // Enrich with AppleSmartBattery IOKit properties (health, cycles, temperature, instant watts)
        let smart = readSmartBattery()
        guard let level = baseLevel ?? smart?.level else { return nil }

        let charging = baseLevel != nil ? baseCharging : (smart?.charging ?? false)
        let pluggedIn = baseLevel != nil ? basePluggedIn : (smart?.pluggedIn ?? false)

        return BatteryReading(
            level: level,
            charging: charging,
            pluggedIn: pluggedIn,
            timeRemainingMinutes: baseTimeRemaining ?? smart?.timeRemainingMinutes,
            powerWatts: smart?.powerWatts,
            healthPercent: smart?.healthPercent,
            nominalCapacityMah: smart?.nominalCapacityMah,
            designCapacityMah: smart?.designCapacityMah,
            nominalCapacityWh: smart?.nominalCapacityWh,
            cycleCount: smart?.cycleCount,
            temperatureC: smart?.temperatureC,
            averageTemperatureC: smart?.averageTemperatureC,
            maxTemperatureC: smart?.maxTemperatureC
        )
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

    private static func readSmartBattery() -> SmartBatteryDetails? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsUnmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsUnmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsUnmanaged?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        if let installed = props["BatteryInstalled"] as? Bool, !installed {
            return nil
        }

        let isCharging = props["IsCharging"] as? Bool ?? false
        let external = props["ExternalConnected"] as? Bool ?? false

        var level: Double?
        if let cur = (props["CurrentCapacity"] as? NSNumber)?.doubleValue,
           let maxCap = (props["MaxCapacity"] as? NSNumber)?.doubleValue,
           maxCap > 0 {
            level = min(1, max(0, cur / maxCap))
        }

        let design = (props["DesignCapacity"] as? NSNumber)?.intValue
        let nominal = (props["NominalChargeCapacity"] as? NSNumber)?.intValue
            ?? (props["AppleRawMaxCapacity"] as? NSNumber)?.intValue

        var nominalWh: Double?
        if let n = nominal, n > 0 {
            let voltageMv = (props["Voltage"] as? NSNumber)?.doubleValue
            let volts = (voltageMv != nil && voltageMv! > 5000 && voltageMv! < 30000) ? (voltageMv! / 1000.0) : 11.4
            nominalWh = (Double(n) / 1000.0) * volts
        }

        var healthPct: Double?
        if let n = nominal, let d = design, d > 0 {
            healthPct = min(100.0, max(0.0, (Double(n) / Double(d)) * 100.0))
        }

        let cycles = (props["CycleCount"] as? NSNumber)?.intValue

        var tempC: Double?
        if let rawTemp = (props["Temperature"] as? NSNumber)?.doubleValue, rawTemp > 500, rawTemp < 10000 {
            tempC = rawTemp / 100.0
        }

        var avgTempC: Double?
        var maxTempC: Double?
        if let bdata = props["BatteryData"] as? [String: Any],
           let lifetime = bdata["LifetimeData"] as? [String: Any] {
            if let rawAvg = (lifetime["AverageTemperature"] as? NSNumber)?.doubleValue, rawAvg > 0 {
                avgTempC = rawAvg > 100 ? rawAvg / 10.0 : rawAvg
            }
            if let rawMax = (lifetime["MaximumTemperature"] as? NSNumber)?.doubleValue, rawMax > 0 {
                maxTempC = rawMax > 100 ? rawMax / 10.0 : rawMax
            }
        }

        var watts: Double?
        // Prefer Apple Silicon `PowerTelemetryData["SystemLoad"]` (mW): gives true system consumption
        // even when plugged into AC or held at a charge limit (e.g. AlDente) where battery current is 0 mA.
        if let telemetry = props["PowerTelemetryData"] as? [String: Any],
           let sysLoadMw = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue,
           sysLoadMw.isFinite, sysLoadMw >= 50.0, sysLoadMw < 200_000.0 {
            watts = sysLoadMw / 1000.0
        } else if let mv = (props["Voltage"] as? NSNumber)?.doubleValue,
                  let ampNum = props["InstantAmperage"] as? NSNumber {
            let signedMa = Int64(bitPattern: ampNum.uint64Value)
            let w = abs(mv * Double(signedMa)) / 1_000_000.0
            if w.isFinite && w >= 0.05 && w < 200.0 {
                watts = w
            }
        }

        var timeRem: Int?
        let remKey = isCharging ? "AvgTimeToFull" : "AvgTimeToEmpty"
        if let mins = (props[remKey] as? NSNumber)?.intValue ?? (props["TimeRemaining"] as? NSNumber)?.intValue,
           mins > 0, mins < 3000 {
            timeRem = mins
        }

        return SmartBatteryDetails(
            level: level,
            charging: isCharging,
            pluggedIn: external,
            timeRemainingMinutes: timeRem,
            powerWatts: watts,
            healthPercent: healthPct,
            nominalCapacityMah: nominal,
            designCapacityMah: design,
            nominalCapacityWh: nominalWh,
            cycleCount: cycles,
            temperatureC: tempC,
            averageTemperatureC: avgTempC,
            maxTemperatureC: maxTempC
        )
    }
}
