import Foundation

// MARK: - SQLite Queries (Single-Pass BatteryUI + Backlight / Frontmost / Coalition)

extension PowerlogReader {
    internal struct RawBatteryUIRow {
        let ts: Double
        let levelPercent: Double // 0...100
        let charging: Bool
    }

    internal static func readTimeOffset(db: SQLiteSnapshotReader) -> Double {
        let val = db.scalarDouble(
            "SELECT system FROM PLStorageOperator_EventForward_TimeOffset ORDER BY ID DESC LIMIT 1;"
        )
        guard let val, val.isFinite, abs(val) < 86_400 else { return 0 }
        return val
    }

    /// Reads `PLBatteryAgent_EventBackward_BatteryUI` once for the largest required span
    /// so backfill (36h), last-charged (14d), idle stretches, and 30-day drain slope share a single table scan.
    internal static func readBatteryUIRows(
        db: SQLiteSnapshotReader,
        offset: Double,
        windowStart: Double,
        windowEnd: Double
    ) -> [RawBatteryUIRow] {
        let rawStart = windowStart - offset
        let rawEnd = windowEnd - offset + 120.0

        var rows: [RawBatteryUIRow] = []
        db.query(
            """
            SELECT timestamp, Level, IsCharging
            FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawStart), .double(rawEnd)]
        ) { row in
            let ts = row.double(0) + offset
            let lvl = row.double(1)
            let chg = row.int(2) != 0
            if ts > 0 && ts.isFinite && ts <= windowEnd && lvl.isFinite && (0...100).contains(lvl) {
                rows.append(RawBatteryUIRow(ts: ts, levelPercent: lvl, charging: chg))
            }
        }
        return rows
    }

    internal static func readBacklightEvents(
        db: SQLiteSnapshotReader,
        offset: Double,
        windowStart: Double,
        windowEnd: Double
    ) -> (initialActive: Bool?, events: [BacklightEvent]) {
        let rawStart = windowStart - offset
        let rawEnd = windowEnd - offset + 120.0

        var initialActive: Bool?
        db.query(
            """
            SELECT Active FROM PLDisplayAgent_EventPoint_Display
            WHERE Block = 'Backlight' AND timestamp < ?
            ORDER BY timestamp DESC LIMIT 1;
            """,
            bindings: [.double(rawStart)]
        ) { row in
            initialActive = (row.int(0) != 0)
        }

        var events: [BacklightEvent] = []
        db.query(
            """
            SELECT timestamp, Active FROM PLDisplayAgent_EventPoint_Display
            WHERE Block = 'Backlight' AND timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawStart), .double(rawEnd)]
        ) { row in
            let ts = row.double(0) + offset
            if ts.isFinite && ts > 0 && ts <= windowEnd {
                events.append(BacklightEvent(timestamp: ts, active: row.int(1) != 0))
            }
        }
        return (initialActive, events)
    }

    internal static func readFrontmostEvents(
        db: SQLiteSnapshotReader,
        offset: Double,
        windowStart: Double,
        windowEnd: Double
    ) -> (initialBundle: String?, events: [FrontmostEvent]) {
        let rawStart = windowStart - offset
        let rawEnd = windowEnd - offset + 120.0

        var initialBundle: String?
        db.query(
            """
            SELECT BundleID FROM PLApplicationAgent_EventForward_FrontmostApp
            WHERE timestamp < ?
            ORDER BY timestamp DESC LIMIT 1;
            """,
            bindings: [.double(rawStart)]
        ) { row in
            initialBundle = row.string(0)
        }

        var events: [FrontmostEvent] = []
        db.query(
            """
            SELECT timestamp, BundleID FROM PLApplicationAgent_EventForward_FrontmostApp
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawStart), .double(rawEnd)]
        ) { row in
            // Preserve NULL/empty BundleID rows as "" so transitions to lockscreen/no-frontmost
            // properly close the previous app's foreground interval.
            let bid = row.string(1) ?? ""
            let ts = row.double(0) + offset
            if ts.isFinite && ts > 0 && ts <= windowEnd {
                events.append(FrontmostEvent(timestamp: ts, bundleID: bid))
            }
        }
        return (initialBundle, events)
    }

    internal static func readCoalitionRows(
        db: SQLiteSnapshotReader,
        offset: Double,
        windowStart: Double,
        windowEnd: Double
    ) -> [CoalitionIntervalRow] {
        let rawStart = windowStart - offset
        let rawEnd = windowEnd - offset + 120.0

        var rows: [CoalitionIntervalRow] = []
        db.query(
            """
            SELECT
                timestamp,
                timestampEnd,
                BundleId,
                LaunchdName,
                (COALESCE(energy, 0) + COALESCE(gpu_energy_nj, 0) + COALESCE(ane_energy_nj, 0)) / 1e9,
                COALESCE(gpu_energy_nj, 0) / 1e9,
                COALESCE(cpu_time, 0),
                COALESCE(platform_idle_wakeups, 0)
            FROM PLCoalitionAgent_EventInterval_CoalitionInterval
            WHERE COALESCE(timestampEnd, timestamp) >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawStart), .double(rawEnd)]
        ) { row in
            let s = row.double(0) + offset
            let rawE = row.optionalDouble(1).map { $0 + offset } ?? s
            // Keep true unclamped end timestamp so proration divides by the full interval duration.
            let e = max(s, rawE)
            let j = row.double(4)
            let gpuJ = row.double(5)
            let cpuS = row.double(6)
            let wakeups = row.double(7)
            guard s.isFinite, e.isFinite, s <= windowEnd, j.isFinite, cpuS.isFinite else { return }
            rows.append(CoalitionIntervalRow(
                start: s,
                end: e,
                bundleID: row.string(2),
                launchdName: row.string(3),
                energyJoules: max(0, j),
                gpuJoules: max(0, gpuJ),
                cpuSeconds: max(0, cpuS),
                idleWakeups: max(0, wakeups)
            ))
        }
        return rows
    }

    internal static func readAggregateScreenOn(
        db: SQLiteSnapshotReader,
        offset: Double,
        nowTs: Double
    ) -> [Int: Double] {
        let screenRawCutoff = (nowTs - 26 * 3600.0) - offset
        let rawNow = nowTs - offset + 120.0
        var aggregateScreenOnByHour: [Int: Double] = [:]
        db.query(
            """
            SELECT timestamp, ScreenOn
            FROM PLDisplayAgent_Aggregate_ScreenOn
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(screenRawCutoff), .double(rawNow + 3600.0)]
        ) { row in
            let ts = row.double(0) + offset
            let secs = row.double(1)
            if ts > 0 && secs.isFinite && secs >= 0 {
                // Aggregate rows align near top-of-hour (±60s with TimeOffset), round to nearest hour start
                let hourKey = Int(floor((ts + 60.0) / 3600.0))
                let mins = min(60.0, max(0.0, secs / 60.0))
                aggregateScreenOnByHour[hourKey] = max(aggregateScreenOnByHour[hourKey] ?? 0, mins)
            }
        }
        return aggregateScreenOnByHour
    }
}
