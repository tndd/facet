import Foundation
import SQLite3

/// Reads read-only macOS battery & per-app coalition energy history from `/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL`
/// (world-readable on macOS — the exact database used by System Settings → Battery) with a graceful `pmset -g log` fallback.
public enum PowerlogReader {
    public static let powerlogPath = "/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL"

    public struct BatteryBackfillResult: Sendable {
        public let samples: [BatterySample]
        public let lastChargedDate: Date?
        public let lastChargedPercent: Int?
        public let screenOnHours: [ScreenOnHourBucket]

        public init(
            samples: [BatterySample],
            lastChargedDate: Date? = nil,
            lastChargedPercent: Int? = nil,
            screenOnHours: [ScreenOnHourBucket] = []
        ) {
            self.samples = samples
            self.lastChargedDate = lastChargedDate
            self.lastChargedPercent = lastChargedPercent
            self.screenOnHours = screenOnHours
        }
    }

    public struct EnergyBreakdownResult: Sendable {
        public let items: [AppEnergyItem]
        public let totalJoules: Double
        public let windowHours: Double

        public init(items: [AppEnergyItem], totalJoules: Double, windowHours: Double) {
            self.items = items
            self.totalJoules = totalJoules
            self.windowHours = windowHours
        }
    }

    // MARK: - Open Read-Only Immutable SQLite Connection
    private static func openPowerlogReadOnly(path: String = powerlogPath) -> OpaquePointer? {
        guard FileManager.default.isReadableFile(atPath: path) else { return nil }
        let uri = "file:\(path)?mode=ro&immutable=1"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            return nil
        }
        return db
    }

    // MARK: - 1. 24h Battery Backfill + Last Charged Info
    public static func readBatteryBackfill(now: Date = Date(), hours: Double = 36.0) -> BatteryBackfillResult {
        if let result = readBatteryFromPowerlog(now: now, hours: hours), !result.samples.isEmpty {
            return result
        }
        return readBatteryFromPmsetLog(now: now, hours: hours)
    }

    private static func readBatteryFromPowerlog(now: Date, hours: Double) -> BatteryBackfillResult? {
        guard let db = openPowerlogReadOnly() else { return nil }
        defer { sqlite3_close(db) }

        let cutoff = now.timeIntervalSince1970 - hours * 3600.0
        var rawRows: [(ts: Double, level: Double, charging: Bool)] = []

        let sql = """
        SELECT timestamp, Level, IsCharging
        FROM PLBatteryAgent_EventBackward_BatteryUI
        WHERE timestamp >= ? AND timestamp <= ?
        ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970 + 60)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let ts = sqlite3_column_double(stmt, 0)
                let lvl = sqlite3_column_double(stmt, 1)
                let chg = sqlite3_column_int(stmt, 2) != 0
                if ts > 0 && lvl.isFinite && (0...100).contains(lvl) {
                    rawRows.append((ts: ts, level: lvl / 100.0, charging: chg))
                }
            }
        }

        // Read hourly Screen-On seconds (PLDisplayAgent_Aggregate_ScreenOn) for the past 25 hours
        var screenOnByHour: [Int: Double] = [:]
        let screenCutoff = now.timeIntervalSince1970 - 26 * 3600.0
        let screenSql = """
        SELECT timestamp, ScreenOn
        FROM PLDisplayAgent_Aggregate_ScreenOn
        WHERE timestamp >= ? AND timestamp <= ?
        ORDER BY timestamp ASC;
        """
        var sStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, screenSql, -1, &sStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(sStmt) }
            sqlite3_bind_double(sStmt, 1, screenCutoff)
            sqlite3_bind_double(sStmt, 2, now.timeIntervalSince1970 + 3600)
            while sqlite3_step(sStmt) == SQLITE_ROW {
                let ts = sqlite3_column_double(sStmt, 0)
                let secs = sqlite3_column_double(sStmt, 1)
                if ts > 0 && secs.isFinite && secs >= 0 {
                    let hourKey = Int(floor(ts / 3600.0))
                    let mins = min(60.0, max(0.0, secs / 60.0))
                    screenOnByHour[hourKey] = max(screenOnByHour[hourKey] ?? 0, mins)
                }
            }
        }

        let currentHourKey = Int(floor(now.timeIntervalSince1970 / 3600.0))
        let hasScreenOnData = !screenOnByHour.isEmpty

        // Tag sleep vs active intervals:
        // Use actual ScreenOn data when available (prevents brief Wi-Fi DarkWakes from falsely looking "active"),
        // falling back to sample-gap heuristic (>= 25 min gap) for the current WAL-pending hour or if ScreenOn is unavailable.
        var samples: [BatterySample] = []
        samples.reserveCapacity(rawRows.count)
        for i in 0..<rawRows.count {
            let row = rawRows[i]
            let prevGap = i > 0 ? (row.ts - rawRows[i - 1].ts) : 0
            let nextGap = (i + 1 < rawRows.count) ? (rawRows[i + 1].ts - row.ts) : 0
            let hourKey = Int(floor(row.ts / 3600.0))

            let isSleep: Bool
            if row.charging {
                isSleep = false
            } else if hasScreenOnData && hourKey < currentHourKey {
                let minsOn = screenOnByHour[hourKey] ?? 0
                isSleep = (minsOn < 1.0)
            } else {
                isSleep = (prevGap >= 1500 || nextGap >= 1500)
            }

            samples.append(BatterySample(
                date: Date(timeIntervalSince1970: row.ts),
                level: row.level,
                charging: row.charging,
                isSleep: isSleep
            ))
        }

        let screenOnBuckets = screenOnByHour
            .sorted { $0.key < $1.key }
            .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }

        // Find last charged timestamp & level within past 14 days
        var lastChargedDate: Date?
        var lastChargedPercent: Int?
        let lastChargeCutoff = now.timeIntervalSince1970 - 14 * 86400.0
        let chargeSql = """
        SELECT timestamp, Level
        FROM PLBatteryAgent_EventBackward_BatteryUI
        WHERE timestamp >= ? AND IsCharging = 1
        ORDER BY timestamp DESC
        LIMIT 1;
        """
        var cStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, chargeSql, -1, &cStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(cStmt) }
            sqlite3_bind_double(cStmt, 1, lastChargeCutoff)
            if sqlite3_step(cStmt) == SQLITE_ROW {
                let ts = sqlite3_column_double(cStmt, 0)
                let lvl = sqlite3_column_double(cStmt, 1)
                if ts > 0 && lvl.isFinite {
                    lastChargedDate = Date(timeIntervalSince1970: ts)
                    lastChargedPercent = Int(lvl.rounded())
                }
            }
        }

        return BatteryBackfillResult(
            samples: samples,
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent,
            screenOnHours: screenOnBuckets
        )
    }

    /// Fallback parser for `pmset -g log` in case Powerlog schema changes in a future macOS release.
    public static func parsePmsetLog(_ output: String, now: Date = Date(), hours: Double = 36.0) -> BatteryBackfillResult {
        let cutoff = now.addingTimeInterval(-hours * 3600.0)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        var samples: [BatterySample] = []
        var lastChargedDate: Date?
        var lastChargedPercent: Int?

        for line in output.split(separator: "\n") {
            guard line.count >= 26, line.contains("Charge:") else { continue }
            let datePrefix = String(line.prefix(25))
            guard let date = df.date(from: datePrefix) else { continue }

            // Extract Charge:NN or Charge: NN
            guard let range = line.range(of: "Charge:") else { continue }
            let after = line[range.upperBound...].drop(while: { $0 == " " })
            let digits = after.prefix(while: { $0.isNumber })
            guard let pct = Int(digits), (0...100).contains(pct) else { continue }

            let isAC = line.contains("Using AC")
            let isSleepLine = line.contains("DarkWake") || line.contains("Entering Sleep")

            if isAC {
                if lastChargedDate == nil || date > lastChargedDate! {
                    lastChargedDate = date
                    lastChargedPercent = pct
                }
            }

            if date >= cutoff && date <= now {
                samples.append(BatterySample(
                    date: date,
                    level: Double(pct) / 100.0,
                    charging: isAC,
                    isSleep: isSleepLine && !isAC
                ))
            }
        }

        return BatteryBackfillResult(
            samples: samples.sorted { $0.date < $1.date },
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent
        )
    }

    private static func readBatteryFromPmsetLog(now: Date, hours: Double) -> BatteryBackfillResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g", "log"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let str = String(data: data, encoding: .utf8) else {
                return BatteryBackfillResult(samples: [])
            }
            return parsePmsetLog(str, now: now, hours: hours)
        } catch {
            return BatteryBackfillResult(samples: [])
        }
    }

    // MARK: - 2. Per-App Energy Consumption (Coalition Real Joules)
    public static func readTopAppEnergy(
        hours: Double = 12.0,
        limit: Int = 8,
        now: Date = Date(),
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> EnergyBreakdownResult {
        guard let db = openPowerlogReadOnly() else {
            return EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: hours)
        }
        defer { sqlite3_close(db) }

        let cutoff = now.timeIntervalSince1970 - hours * 3600.0
        let sql = """
        SELECT
            BundleId,
            SUM(COALESCE(energy, 0) + COALESCE(gpu_energy_nj, 0) + COALESCE(ane_energy_nj, 0)) / 1e9 AS total_j,
            SUM(COALESCE(cpu_time, 0)) AS cpu_s,
            SUM(COALESCE(gpu_energy_nj, 0)) / 1e9 AS gpu_j
        FROM PLCoalitionAgent_EventInterval_CoalitionInterval
        WHERE timestamp >= ?
          AND BundleId IS NOT NULL
          AND BundleId != ''
        GROUP BY BundleId
        HAVING total_j > 0.2
        ORDER BY total_j DESC;
        """

        struct RawRow {
            let bundleID: String
            let joules: Double
            let cpuSeconds: Double
            let gpuJoules: Double
        }

        var rows: [RawRow] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff)

            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
                let bid = String(cString: cStr)
                let j = sqlite3_column_double(stmt, 1)
                let cpuS = sqlite3_column_double(stmt, 2)
                let gpuJ = sqlite3_column_double(stmt, 3)
                if j.isFinite && j > 0 {
                    rows.append(RawRow(bundleID: bid, joules: j, cpuSeconds: max(0, cpuS), gpuJoules: max(0, gpuJ)))
                }
            }
        }

        let totalJ = rows.reduce(0.0) { $0 + $1.joules }
        guard totalJ > 0 else {
            return EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: hours)
        }

        var items: [AppEnergyItem] = []
        for row in rows.prefix(limit) {
            let resolved = resolveBundle(row.bundleID)
            let share = (row.joules / totalJ) * 100.0
            let gpuShare = row.joules > 0 ? (row.gpuJoules / row.joules) : 0

            let tag: String?
            if share >= 35.0 {
                tag = "高消費"
            } else if gpuShare >= 0.22 && row.gpuJoules >= 5.0 {
                tag = "GPU使用"
            } else {
                tag = nil
            }

            items.append(AppEnergyItem(
                id: row.bundleID,
                bundleID: row.bundleID,
                displayName: resolved.name,
                appPath: resolved.path,
                energyJoules: row.joules,
                sharePercent: share,
                cpuSeconds: row.cpuSeconds,
                gpuJoules: row.gpuJoules,
                tag: tag
            ))
        }

        return EnergyBreakdownResult(items: items, totalJoules: totalJ, windowHours: hours)
    }
}
