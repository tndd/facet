import Foundation

/// Reads read-only macOS battery, display-on, frontmost-app, and per-app coalition energy history
/// from `/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL` (including `-wal` updates)
/// with a graceful `pmset -g log` fallback.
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

    /// Unified single-snapshot result so the dashboard only opens/copies Powerlog once per refresh.
    public struct DashboardSnapshot: Sendable {
        public let battery: BatteryBackfillResult?
        public let energy: EnergyBreakdownResult
        public let idleReport: IdleDrainReport
        public let powerRates: [AppPowerRateItem]
        public let slopeStats: BatteryDrainSlopeStats?

        public init(
            battery: BatteryBackfillResult?,
            energy: EnergyBreakdownResult,
            idleReport: IdleDrainReport,
            powerRates: [AppPowerRateItem] = [],
            slopeStats: BatteryDrainSlopeStats? = nil
        ) {
            self.battery = battery
            self.energy = energy
            self.idleReport = idleReport
            self.powerRates = powerRates
            self.slopeStats = slopeStats
        }
    }

    // MARK: - Internal Raw Records (also exposed for unit testing)

    public struct BacklightEvent: Equatable, Sendable {
        public let timestamp: Double
        public let active: Bool
        public init(timestamp: Double, active: Bool) {
            self.timestamp = timestamp
            self.active = active
        }
    }

    public struct FrontmostEvent: Equatable, Sendable {
        public let timestamp: Double
        public let bundleID: String
        public init(timestamp: Double, bundleID: String) {
            self.timestamp = timestamp
            self.bundleID = bundleID
        }
    }

    public struct CoalitionIntervalRow: Equatable, Sendable {
        public let start: Double
        public let end: Double
        public let bundleID: String?
        public let launchdName: String?
        public let energyJoules: Double
        public let gpuJoules: Double
        public let cpuSeconds: Double
        public let idleWakeups: Double

        public init(
            start: Double,
            end: Double,
            bundleID: String?,
            launchdName: String?,
            energyJoules: Double,
            gpuJoules: Double,
            cpuSeconds: Double,
            idleWakeups: Double
        ) {
            self.start = start
            self.end = end
            self.bundleID = bundleID
            self.launchdName = launchdName
            self.energyJoules = energyJoules
            self.gpuJoules = gpuJoules
            self.cpuSeconds = cpuSeconds
            self.idleWakeups = idleWakeups
        }
    }

    // MARK: - Unified Dashboard Snapshot (Single WAL Snapshot Open)

    public static func readDashboardSnapshot(
        includeBatteryBackfill: Bool = true,
        energyHours: Double = 24.0,
        limit: Int = 8,
        now: Date = Date(),
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> DashboardSnapshot {
        guard let db = SQLiteSnapshotReader(path: powerlogPath, includeWAL: true) else {
            let fallbackBattery = includeBatteryBackfill ? readBatteryFromPmsetLog(now: now, hours: 36.0) : nil
            return DashboardSnapshot(
                battery: fallbackBattery,
                energy: EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: energyHours),
                idleReport: IdleDrainReport(windowHours: energyHours)
            )
        }

        let offset = readTimeOffset(db: db)
        let nowTs = now.timeIntervalSince1970
        let windowSpan = max(36.0, energyHours)
        let backlightWindowStart = nowTs - windowSpan * 3600.0
        let (initialBacklight, backlightEvents) = readBacklightEvents(
            db: db,
            offset: offset,
            windowStart: backlightWindowStart,
            windowEnd: nowTs
        )

        let battery: BatteryBackfillResult?
        if includeBatteryBackfill {
            let plBattery = readBatteryFromDB(
                db: db,
                offset: offset,
                now: now,
                hours: 36.0,
                initialBacklight: initialBacklight,
                backlightEvents: backlightEvents
            )
            if !plBattery.samples.isEmpty {
                battery = plBattery
            } else {
                battery = readBatteryFromPmsetLog(now: now, hours: 36.0)
            }
        } else {
            battery = nil
        }

        let (energy, idleReport, powerRates) = readEnergyAndIdleFromDB(
            db: db,
            offset: offset,
            hours: energyHours,
            limit: limit,
            now: now,
            initialBacklight: initialBacklight,
            backlightEvents: backlightEvents,
            resolveBundle: resolveBundle
        )

        let slopeStats: BatteryDrainSlopeStats?
        if includeBatteryBackfill {
            slopeStats = readDrainSlopeStatsFromDB(db: db, offset: offset, now: now)
        } else {
            slopeStats = nil
        }

        return DashboardSnapshot(
            battery: battery,
            energy: energy,
            idleReport: idleReport,
            powerRates: powerRates,
            slopeStats: slopeStats
        )
    }

    // MARK: - Legacy Individual Entry Points (Preserved for Compatibility & Tests)

    public static func readBatteryBackfill(now: Date = Date(), hours: Double = 36.0) -> BatteryBackfillResult {
        if let db = SQLiteSnapshotReader(path: powerlogPath, includeWAL: true) {
            let offset = readTimeOffset(db: db)
            let nowTs = now.timeIntervalSince1970
            let (initialBL, blEvents) = readBacklightEvents(
                db: db,
                offset: offset,
                windowStart: nowTs - hours * 3600.0,
                windowEnd: nowTs
            )
            let result = readBatteryFromDB(
                db: db,
                offset: offset,
                now: now,
                hours: hours,
                initialBacklight: initialBL,
                backlightEvents: blEvents
            )
            if !result.samples.isEmpty {
                return result
            }
        }
        return readBatteryFromPmsetLog(now: now, hours: hours)
    }

    public static func readTopAppEnergy(
        hours: Double = 24.0,
        limit: Int = 8,
        now: Date = Date(),
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> EnergyBreakdownResult {
        guard let db = SQLiteSnapshotReader(path: powerlogPath, includeWAL: true) else {
            return EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: hours)
        }
        let offset = readTimeOffset(db: db)
        let nowTs = now.timeIntervalSince1970
        let (initialBL, blEvents) = readBacklightEvents(
            db: db,
            offset: offset,
            windowStart: nowTs - hours * 3600.0,
            windowEnd: nowTs
        )
        return readEnergyAndIdleFromDB(
            db: db,
            offset: offset,
            hours: hours,
            limit: limit,
            now: now,
            initialBacklight: initialBL,
            backlightEvents: blEvents,
            resolveBundle: resolveBundle
        ).0
    }

    // MARK: - SQLite Queries

    private static func readTimeOffset(db: SQLiteSnapshotReader) -> Double {
        let val = db.scalarDouble(
            "SELECT system FROM PLStorageOperator_EventForward_TimeOffset ORDER BY ID DESC LIMIT 1;"
        )
        guard let val, val.isFinite, abs(val) < 86_400 else { return 0 }
        return val
    }

    private static func readBacklightEvents(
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
            let ts = min(windowEnd, row.double(0) + offset)
            if ts.isFinite && ts > 0 {
                events.append(BacklightEvent(timestamp: ts, active: row.int(1) != 0))
            }
        }
        return (initialActive, events)
    }

    private static func readFrontmostEvents(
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
            guard let bid = row.string(1), !bid.isEmpty else { return }
            let ts = min(windowEnd, row.double(0) + offset)
            if ts.isFinite && ts > 0 {
                events.append(FrontmostEvent(timestamp: ts, bundleID: bid))
            }
        }
        return (initialBundle, events)
    }

    private static func readCoalitionRows(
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
            let e = max(s, min(windowEnd, rawE))
            let j = row.double(4)
            let gpuJ = row.double(5)
            let cpuS = row.double(6)
            let wakeups = row.double(7)
            guard s.isFinite, e.isFinite, j.isFinite, cpuS.isFinite else { return }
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

    private static func readBatteryFromDB(
        db: SQLiteSnapshotReader,
        offset: Double,
        now: Date,
        hours: Double,
        initialBacklight: Bool?,
        backlightEvents: [BacklightEvent]
    ) -> BatteryBackfillResult {
        let nowTs = now.timeIntervalSince1970
        let cutoff = nowTs - hours * 3600.0
        let rawCutoff = cutoff - offset
        let rawNow = nowTs - offset + 120.0

        var rawRows: [(ts: Double, level: Double, charging: Bool)] = []
        db.query(
            """
            SELECT timestamp, Level, IsCharging
            FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawCutoff), .double(rawNow)]
        ) { row in
            let ts = min(nowTs, row.double(0) + offset)
            let lvl = row.double(1)
            let chg = row.int(2) != 0
            if ts > 0 && ts.isFinite && lvl.isFinite && (0...100).contains(lvl) {
                rawRows.append((ts: ts, level: lvl / 100.0, charging: chg))
            }
        }

        // Exact Screen-On & Screen-Off intervals from Backlight events when available
        let hasBacklight = (initialBacklight != nil) || !backlightEvents.isEmpty
        let screenOffIntervals: [(Double, Double)]
        let screenOnBuckets: [ScreenOnHourBucket]
        var aggregateScreenOnByHour: [Int: Double] = [:]

        if hasBacklight {
            let screenStart = nowTs - 26 * 3600.0
            let onIntervals = buildBacklightIntervals(
                events: backlightEvents,
                windowStart: screenStart,
                windowEnd: nowTs,
                initialActive: initialBacklight ?? false,
                wantActive: true
            )
            screenOnBuckets = hourlyScreenOnBuckets(from: onIntervals, windowStart: screenStart, windowEnd: nowTs)
            screenOffIntervals = buildBacklightIntervals(
                events: backlightEvents,
                windowStart: cutoff,
                windowEnd: nowTs,
                initialActive: initialBacklight ?? false,
                wantActive: false
            )
        } else {
            let screenRawCutoff = (nowTs - 26 * 3600.0) - offset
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
            screenOnBuckets = aggregateScreenOnByHour
                .sorted { $0.key < $1.key }
                .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
            screenOffIntervals = []
        }

        let currentHourKey = Int(floor(nowTs / 3600.0))
        let hasAggregateScreenOn = !aggregateScreenOnByHour.isEmpty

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
            } else if hasBacklight {
                isSleep = screenOffIntervals.contains { row.ts >= $0.0 && row.ts <= $0.1 }
            } else if hasAggregateScreenOn && hourKey < currentHourKey {
                let minsOn = aggregateScreenOnByHour[hourKey] ?? 0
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

        // Last charged timestamp & level within past 14 days
        var lastChargedDate: Date?
        var lastChargedPercent: Int?
        let lastChargeRawCutoff = (nowTs - 14 * 86400.0) - offset
        db.query(
            """
            SELECT timestamp, Level
            FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp >= ? AND IsCharging = 1
            ORDER BY timestamp DESC
            LIMIT 1;
            """,
            bindings: [.double(lastChargeRawCutoff)]
        ) { row in
            let ts = min(nowTs, row.double(0) + offset)
            let lvl = row.double(1)
            if ts > 0 && lvl.isFinite {
                lastChargedDate = Date(timeIntervalSince1970: ts)
                lastChargedPercent = Int(lvl.rounded())
            }
        }

        return BatteryBackfillResult(
            samples: samples,
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent,
            screenOnHours: screenOnBuckets
        )
    }

    private static func readEnergyAndIdleFromDB(
        db: SQLiteSnapshotReader,
        offset: Double,
        hours: Double,
        limit: Int,
        now: Date,
        initialBacklight: Bool?,
        backlightEvents: [BacklightEvent],
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> (EnergyBreakdownResult, IdleDrainReport, [AppPowerRateItem]) {
        let nowTs = now.timeIntervalSince1970
        let windowStart = nowTs - hours * 3600.0
        let hasBacklight = (initialBacklight != nil) || !backlightEvents.isEmpty

        let screenOnIntervals: [(Double, Double)]
        let screenOffIntervals: [(Double, Double)]
        if hasBacklight {
            screenOnIntervals = buildBacklightIntervals(
                events: backlightEvents,
                windowStart: windowStart,
                windowEnd: nowTs,
                initialActive: initialBacklight ?? false,
                wantActive: true
            )
            screenOffIntervals = buildBacklightIntervals(
                events: backlightEvents,
                windowStart: windowStart,
                windowEnd: nowTs,
                initialActive: initialBacklight ?? false,
                wantActive: false
            )
        } else {
            screenOnIntervals = [(windowStart, nowTs)]
            screenOffIntervals = []
        }

        let (initialFrontmost, frontmostEvents) = readFrontmostEvents(
            db: db,
            offset: offset,
            windowStart: windowStart,
            windowEnd: nowTs
        )
        let fgIntervalsByBundle = foregroundIntervalsByBundle(
            events: frontmostEvents,
            screenOnIntervals: screenOnIntervals,
            windowStart: windowStart,
            windowEnd: nowTs,
            initialBundle: initialFrontmost
        )
        let fgByBundle = fgIntervalsByBundle.mapValues { intervals in
            intervals.reduce(0.0) { $0 + ($1.1 - $1.0) }
        }

        let coalitionRows = readCoalitionRows(
            db: db,
            offset: offset,
            windowStart: windowStart,
            windowEnd: nowTs
        )

        let powerRates = computeForegroundPowerRates(
            foregroundIntervalsByBundle: fgIntervalsByBundle,
            coalitionRows: coalitionRows,
            minForegroundSeconds: 180.0,
            limit: max(limit, 12),
            resolveBundle: resolveBundle
        )

        // Read BatteryUI samples for stretch battery-drop computation
        var batteryPoints: [(ts: Double, level: Int, charging: Bool)] = []
        db.query(
            """
            SELECT timestamp, Level, IsCharging
            FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(windowStart - offset - 3600.0), .double(nowTs - offset + 120.0)]
        ) { row in
            let ts = min(nowTs, row.double(0) + offset)
            let lvl = row.double(1)
            let chg = row.int(2) != 0
            if ts > 0 && lvl.isFinite && (0...100).contains(lvl) {
                batteryPoints.append((ts: ts, level: Int(lvl.rounded()), charging: chg))
            }
        }

        // Analyze idle/sleep stretches & culprits
        let idleReport = analyzeIdleStretches(
            screenOffIntervals: screenOffIntervals,
            batteryPoints: batteryPoints,
            coalitionRows: coalitionRows,
            windowHours: hours,
            limit: limit,
            resolveKey: resolveBundle
        )

        // Build per-bundle idle lookup so the "All" view can flag apps active while idle
        var idleByBundle: [String: (energy: Double, cpu: Double, wakeups: Double)] = [:]
        for culprit in idleReport.culprits {
            if let bid = culprit.bundleID {
                idleByBundle[bid] = (culprit.energyJoules, culprit.cpuSeconds, culprit.idleWakeups)
            }
        }

        // Aggregate all-mode per-app coalition energy (BundleId != nil, prorated to [windowStart, nowTs])
        struct AppAgg {
            var energy: Double = 0
            var gpu: Double = 0
            var cpu: Double = 0
        }
        var appAggs: [String: AppAgg] = [:]

        for row in coalitionRows {
            guard let bid = row.bundleID, !bid.isEmpty else { continue }
            let frac = overlapFraction(rowStart: row.start, rowEnd: row.end, clipStart: windowStart, clipEnd: nowTs)
            guard frac > 0 else { continue }
            var cur = appAggs[bid] ?? AppAgg()
            cur.energy += row.energyJoules * frac
            cur.gpu += row.gpuJoules * frac
            cur.cpu += row.cpuSeconds * frac
            appAggs[bid] = cur
        }

        let sortedApps = appAggs
            .filter { $0.value.energy > 0.2 }
            .sorted { $0.value.energy > $1.value.energy }

        let totalJ = sortedApps.reduce(0.0) { $0 + $1.value.energy }
        guard totalJ > 0 else {
            return (EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: hours), idleReport, powerRates)
        }

        var items: [AppEnergyItem] = []
        for (bid, agg) in sortedApps.prefix(limit) {
            let resolved = resolveBundle(bid)
            let share = (agg.energy / totalJ) * 100.0
            let gpuShare = agg.energy > 0 ? (agg.gpu / agg.energy) : 0
            let idle = idleByBundle[bid] ?? (0, 0, 0)
            let fgSecs = fgByBundle[bid] ?? 0

            let tag: String?
            if idle.energy >= 20.0 || idle.cpu >= 30.0 {
                tag = "スリープ中も稼働"
            } else if share >= 35.0 {
                tag = "高消費"
            } else if gpuShare >= 0.22 && agg.gpu >= 5.0 {
                tag = "GPU使用"
            } else {
                tag = nil
            }

            items.append(AppEnergyItem(
                id: bid,
                bundleID: bid,
                displayName: resolved.name,
                appPath: resolved.path,
                energyJoules: agg.energy,
                sharePercent: share,
                cpuSeconds: agg.cpu,
                gpuJoules: agg.gpu,
                foregroundSeconds: fgSecs,
                idleEnergyJoules: idle.energy,
                idleCpuSeconds: idle.cpu,
                idleWakeups: idle.wakeups,
                tag: tag
            ))
        }

        return (EnergyBreakdownResult(items: items, totalJoules: totalJ, windowHours: hours), idleReport, powerRates)
    }

    private static func readDrainSlopeStatsFromDB(
        db: SQLiteSnapshotReader,
        offset: Double,
        now: Date
    ) -> BatteryDrainSlopeStats {
        let nowTs = now.timeIntervalSince1970
        let rawCutoff = (nowTs - 30.0 * 86_400.0) - offset
        let rawNow = nowTs - offset + 120.0

        var points: [(ts: Double, level: Double, charging: Bool)] = []
        db.query(
            """
            SELECT timestamp, Level, IsCharging
            FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
            """,
            bindings: [.double(rawCutoff), .double(rawNow)]
        ) { row in
            let ts = min(nowTs, row.double(0) + offset)
            let lvl = row.double(1)
            let chg = row.int(2) != 0
            if ts > 0 && ts.isFinite && lvl.isFinite && (0...100).contains(lvl) {
                points.append((ts: ts, level: lvl, charging: chg))
            }
        }
        return computeDrainSlopeStats(points: points, now: now)
    }

    /// Segments 30-day BatteryUI history into continuous active discharge sessions (gap <= 15 min, non-charging)
    /// and computes both the latest active discharge slope (OLS %/hr) and personal P25/Median/P75/P90 baseline.
    public static func computeDrainSlopeStats(
        points: [(ts: Double, level: Double, charging: Bool)],
        now: Date = Date()
    ) -> BatteryDrainSlopeStats {
        let sorted = points.sorted { $0.ts < $1.ts }
        guard sorted.count >= 2 else { return BatteryDrainSlopeStats() }

        // Group consecutive non-charging samples separated by <= 15 min (900s) into active discharge sessions.
        // During sleep, BatteryUI samples are >= 25 min apart, so this cleanly isolates active use.
        var sessions: [[(ts: Double, level: Double)]] = []
        var current: [(ts: Double, level: Double)] = []

        for pt in sorted {
            if pt.charging {
                if current.count >= 2 { sessions.append(current) }
                current = []
                continue
            }
            if let last = current.last, (pt.ts - last.ts > 900.0 || pt.level > last.level + 1.0) {
                if current.count >= 2 { sessions.append(current) }
                current = [(pt.ts, pt.level)]
            } else {
                current.append((pt.ts, pt.level))
            }
        }
        if current.count >= 2 { sessions.append(current) }

        func olsSlopePerHour(_ pts: [(ts: Double, level: Double)]) -> Double? {
            guard pts.count >= 2 else { return nil }
            let t0 = pts[0].ts
            let n = Double(pts.count)
            var sumX = 0.0, sumY = 0.0
            for p in pts {
                sumX += (p.ts - t0) / 3600.0
                sumY += p.level
            }
            let meanX = sumX / n
            let meanY = sumY / n
            var num = 0.0, den = 0.0
            for p in pts {
                let dx = (p.ts - t0) / 3600.0 - meanX
                let dy = p.level - meanY
                num += dx * dy
                den += dx * dx
            }
            guard den > 1e-6 else { return nil }
            return -num / den // positive = discharging %/hr
        }

        let nowTs = now.timeIntervalSince1970
        let cutoff24h = nowTs - 24.0 * 3600.0

        var windowRates: [Double] = []
        var localSlopeBySlot: [Int: Double] = [:]
        var latestRecent: (rate: Double, start: Double, end: Double)?

        for session in sessions {
            guard let first = session.first, let last = session.last else { continue }
            let durH = (last.ts - first.ts) / 3600.0
            guard durH >= 0.30 else { continue } // at least 18 min of active discharge

            // Slide ~45-min sub-windows across each session to build a robust statistical baseline
            var i = 0
            while i < session.count {
                var j = i
                while j + 1 < session.count && (session[j].ts - session[i].ts) < 2700.0 {
                    j += 1
                }
                let subDurH = (session[j].ts - session[i].ts) / 3600.0
                if subDurH >= 0.35, let rate = olsSlopePerHour(Array(session[i...j])) {
                    // Exclude near-zero (< 2.0%/hr) display-off Anti-Sleep stretches from active baseline
                    if rate >= 2.0 && rate <= 60.0 {
                        windowRates.append(rate)
                    }
                    // Map local slope to 15-min slots in the past 24h for chart hover
                    if session[j].ts >= cutoff24h && rate >= 0.2 && rate <= 60.0 {
                        let startSlot = Int(floor(session[i].ts / 900.0))
                        let endSlot = Int(floor(session[j].ts / 900.0))
                        for slot in startSlot...endSlot {
                            localSlopeBySlot[slot] = rate
                        }
                    }
                }
                let step = max(1, (j - i) / 2)
                if j >= session.count - 1 { break }
                i += step
            }

            // Evaluate the trailing ~60 min of this session as the recent-session candidate
            if last.ts >= cutoff24h {
                let tailCut = last.ts - 3600.0
                let tail = session.filter { $0.ts >= tailCut }
                let evalPts = (tail.count >= 3 && (last.ts - tail[0].ts) >= 1080.0) ? tail : session
                if let r = olsSlopePerHour(evalPts), r >= 0.5 && r <= 60.0 {
                    latestRecent = (rate: r, start: evalPts[0].ts, end: last.ts)
                }
            }
        }

        let sortedRates = windowRates.sorted()
        func percentile(_ p: Double) -> Double? {
            guard !sortedRates.isEmpty else { return nil }
            let idx = min(sortedRates.count - 1, max(0, Int(Double(sortedRates.count - 1) * p)))
            return sortedRates[idx]
        }

        let isLive = latestRecent.map { (nowTs - $0.end) <= 1800.0 && !(sorted.last?.charging ?? false) } ?? false

        return BatteryDrainSlopeStats(
            recentRatePerHour: latestRecent?.rate,
            recentStart: latestRecent.map { Date(timeIntervalSince1970: $0.start) },
            recentEnd: latestRecent.map { Date(timeIntervalSince1970: $0.end) },
            isLiveSession: isLive,
            baselineP25: percentile(0.25),
            baselineMedian: percentile(0.50),
            baselineP75: percentile(0.75),
            baselineP90: percentile(0.90),
            baselineWindowCount: sortedRates.count,
            localSlopeBySlot: localSlopeBySlot
        )
    }

    // MARK: - Pure Interval & Culprit Math (Unit-Tested)

    /// Converts Backlight active/inactive edge events into closed intervals within `[windowStart, windowEnd]`.
    public static func buildBacklightIntervals(
        events: [BacklightEvent],
        windowStart: Double,
        windowEnd: Double,
        initialActive: Bool,
        wantActive: Bool
    ) -> [(Double, Double)] {
        guard windowEnd > windowStart else { return [] }
        var intervals: [(Double, Double)] = []
        var openStart: Double? = (initialActive == wantActive) ? windowStart : nil

        for ev in events {
            let t = min(windowEnd, max(windowStart, ev.timestamp))
            if ev.active == wantActive {
                if openStart == nil { openStart = t }
            } else if let s = openStart {
                if t > s { intervals.append((s, t)) }
                openStart = nil
            }
        }
        if let s = openStart, windowEnd > s {
            intervals.append((s, windowEnd))
        }
        return intervals
    }

    /// Buckets screen-on intervals into exact hourly minutes (`0...60`) aligned to clock hours.
    public static func hourlyScreenOnBuckets(
        from intervals: [(Double, Double)],
        windowStart: Double,
        windowEnd: Double
    ) -> [ScreenOnHourBucket] {
        guard windowEnd > windowStart else { return [] }
        var byHour: [Int: Double] = [:]
        for (rawS, rawE) in intervals {
            let s = max(windowStart, rawS)
            let e = min(windowEnd, rawE)
            guard e > s else { continue }
            var cursor = s
            while cursor < e {
                let hourKey = Int(floor(cursor / 3600.0))
                let nextBoundary = Double(hourKey + 1) * 3600.0
                let segEnd = min(e, nextBoundary)
                let mins = (segEnd - cursor) / 60.0
                byHour[hourKey] = min(60.0, (byHour[hourKey] ?? 0) + mins)
                cursor = segEnd
            }
        }
        return byHour
            .sorted { $0.key < $1.key }
            .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
    }

    /// Computes per-bundle screen-on foreground intervals by intersecting FrontmostApp intervals with Backlight-ON intervals.
    public static func foregroundIntervalsByBundle(
        events: [FrontmostEvent],
        screenOnIntervals: [(Double, Double)],
        windowStart: Double,
        windowEnd: Double,
        initialBundle: String?
    ) -> [String: [(Double, Double)]] {
        guard windowEnd > windowStart, !screenOnIntervals.isEmpty else { return [:] }

        var appIntervals: [(Double, Double, String)] = []
        var curStart = windowStart
        var curBundle = initialBundle

        for ev in events {
            let t = min(windowEnd, max(windowStart, ev.timestamp))
            if let bid = curBundle, !bid.isEmpty, bid != "com.apple.loginwindow", t > curStart {
                appIntervals.append((curStart, t, bid))
            }
            curStart = t
            curBundle = ev.bundleID
        }
        if let bid = curBundle, !bid.isEmpty, bid != "com.apple.loginwindow", windowEnd > curStart {
            appIntervals.append((curStart, windowEnd, bid))
        }

        var byBundle: [String: [(Double, Double)]] = [:]
        var sIdx = 0
        for (aStart, aEnd, bid) in appIntervals {
            while sIdx < screenOnIntervals.count && screenOnIntervals[sIdx].1 <= aStart {
                sIdx += 1
            }
            var j = sIdx
            while j < screenOnIntervals.count && screenOnIntervals[j].0 < aEnd {
                let ovS = max(aStart, screenOnIntervals[j].0)
                let ovE = min(aEnd, screenOnIntervals[j].1)
                if ovE > ovS {
                    byBundle[bid, default: []].append((ovS, ovE))
                }
                j += 1
            }
        }
        return byBundle
    }

    /// Computes actual foreground screen-on seconds per BundleID by intersecting FrontmostApp intervals with Backlight-ON intervals.
    public static func foregroundSecondsByBundle(
        events: [FrontmostEvent],
        screenOnIntervals: [(Double, Double)],
        windowStart: Double,
        windowEnd: Double,
        initialBundle: String?
    ) -> [String: Double] {
        foregroundIntervalsByBundle(
            events: events,
            screenOnIntervals: screenOnIntervals,
            windowStart: windowStart,
            windowEnd: windowEnd,
            initialBundle: initialBundle
        ).mapValues { intervals in
            intervals.reduce(0.0) { $0 + ($1.1 - $1.0) }
        }
    }

    /// Computes active foreground power intensity (average Watts = foreground Joules / foreground Seconds)
    /// by prorating Coalition rows strictly against each app's own foreground screen-on intervals,
    /// so background/resident draw does not distort foreground efficiency comparisons.
    public static func computeForegroundPowerRates(
        foregroundIntervalsByBundle: [String: [(Double, Double)]],
        coalitionRows: [CoalitionIntervalRow],
        minForegroundSeconds: Double = 180.0,
        limit: Int = 12,
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> [AppPowerRateItem] {
        var fgSeconds: [String: Double] = [:]
        for (bid, ivs) in foregroundIntervalsByBundle {
            let secs = ivs.reduce(0.0) { $0 + max(0, $1.1 - $1.0) }
            if secs >= minForegroundSeconds {
                fgSeconds[bid] = secs
            }
        }
        guard !fgSeconds.isEmpty else { return [] }

        struct FgAgg {
            var energy: Double = 0
            var gpu: Double = 0
            var cpu: Double = 0
        }
        var aggs: [String: FgAgg] = [:]

        for row in coalitionRows {
            guard let bid = row.bundleID, !bid.isEmpty,
                  fgSeconds[bid] != nil,
                  let ivs = foregroundIntervalsByBundle[bid] else { continue }
            let dur = row.end - row.start
            guard dur > 0.001 else { continue }

            var ovTotal = 0.0
            for (fStart, fEnd) in ivs {
                if fEnd <= row.start { continue }
                if fStart >= row.end { break }
                let ov = min(row.end, fEnd) - max(row.start, fStart)
                if ov > 0 { ovTotal += ov }
            }
            guard ovTotal > 0 else { continue }

            let frac = min(1.0, ovTotal / dur)
            var cur = aggs[bid] ?? FgAgg()
            cur.energy += row.energyJoules * frac
            cur.gpu += row.gpuJoules * frac
            cur.cpu += row.cpuSeconds * frac
            aggs[bid] = cur
        }

        return fgSeconds
            .compactMap { bid, secs -> AppPowerRateItem? in
                guard let agg = aggs[bid], agg.energy > 0.5 else { return nil }
                let resolved = resolveBundle(bid)
                return AppPowerRateItem(
                    id: bid,
                    bundleID: bid,
                    displayName: resolved.name,
                    appPath: resolved.path,
                    foregroundSeconds: secs,
                    foregroundEnergyJoules: agg.energy,
                    foregroundCpuSeconds: agg.cpu,
                    foregroundGpuJoules: agg.gpu,
                    isBrowser: AppPowerRateItem.isBrowserBundleID(bid)
                )
            }
            .sorted { $0.watts > $1.watts }
            .prefix(limit)
            .map { $0 }
    }

    /// Normalizes a Coalition row's BundleId / LaunchdName into a stable grouping key
    /// (collapses UUID-suffixed launchd jobs like `com.openssh.sshd.<UUID>` and `application.<bundle>.<id>.<id>`).
    public static func normalizeProcessKey(bundleID: String?, launchdName: String?) -> (key: String, bundleID: String?)? {
        if let bid = bundleID, !bid.isEmpty {
            return (bid, bid)
        }
        guard let raw = launchdName, !raw.isEmpty else { return nil }

        // application.<bundleID>.<num>.<num>
        if raw.hasPrefix("application.") {
            let parts = raw.split(separator: ".")
            if parts.count >= 4 {
                let trimmed = parts.dropFirst().dropLast(2).joined(separator: ".")
                if !trimmed.isEmpty {
                    return (trimmed, trimmed)
                }
            }
        }

        // Strip trailing UUID (8-4-4-4-12 hex) e.g. com.openssh.sshd.44728784-9B61-4E59-A051-6612537802CD
        if let dotIdx = raw.lastIndex(of: ".") {
            let suffix = String(raw[raw.index(after: dotIdx)...])
            if UUID(uuidString: suffix) != nil {
                let base = String(raw[..<dotIdx])
                if !base.isEmpty { return (base, nil) }
            }
        }

        // Collapse mdworker.shared.* workers
        if raw.hasPrefix("com.apple.mdworker.shared") {
            return ("com.apple.mdworker", nil)
        }

        return (raw, nil)
    }

    /// Analyzes non-charging display-off stretches (>= 30 min) and prorates Coalition energy/CPU/wakeups inside them
    /// to identify apps and daemons that burned battery while idle or asleep.
    public static func analyzeIdleStretches(
        screenOffIntervals: [(Double, Double)],
        batteryPoints: [(ts: Double, level: Int, charging: Bool)],
        coalitionRows: [CoalitionIntervalRow],
        windowHours: Double,
        limit: Int = 8,
        resolveKey: (String) -> (name: String, path: String?)
    ) -> IdleDrainReport {
        let minStretchSeconds: Double = 1800.0 // 30 minutes
        let sortedBattery = batteryPoints.sorted { $0.ts < $1.ts }

        struct CulpritAgg {
            var bundleID: String?
            var energy: Double = 0
            var gpu: Double = 0
            var cpu: Double = 0
            var wakeups: Double = 0
        }

        var stretches: [IdleStretch] = []
        var windowAggs: [String: CulpritAgg] = [:]
        var totalIdleSeconds: Double = 0
        var totalIdleEnergy: Double = 0

        for (rawS, rawE) in screenOffIntervals {
            guard rawE - rawS >= minStretchSeconds else { continue }

            // Check charging samples inside this screen-off stretch:
            // If charging occurred at the start, skip; if charging started partway through
            // (e.g. plugged in before opening lid), truncate the stretch at plug-in.
            let startSample = sortedBattery.last(where: { $0.ts <= rawS + 300 })
            if startSample?.charging == true { continue }

            let inside = sortedBattery.filter { $0.ts > rawS && $0.ts <= rawE }
            let effectiveEnd: Double
            if let firstCharge = inside.first(where: { $0.charging }) {
                effectiveEnd = firstCharge.ts
            } else {
                effectiveEnd = rawE
            }
            guard effectiveEnd - rawS >= minStretchSeconds else { continue }

            let endSample = sortedBattery.last(where: { $0.ts <= effectiveEnd + 180 && !$0.charging })
                ?? sortedBattery.first(where: { $0.ts >= effectiveEnd && $0.ts <= effectiveEnd + 300 && !$0.charging })
            let startPct = startSample?.level
            let endPct = endSample?.level

            var stretchAggs: [String: CulpritAgg] = [:]
            var stretchEnergy: Double = 0

            for row in coalitionRows {
                let frac = overlapFraction(rowStart: row.start, rowEnd: row.end, clipStart: rawS, clipEnd: effectiveEnd)
                guard frac > 0 else { continue }
                guard let norm = normalizeProcessKey(bundleID: row.bundleID, launchdName: row.launchdName) else { continue }

                let e = row.energyJoules * frac
                let g = row.gpuJoules * frac
                let c = row.cpuSeconds * frac
                let w = row.idleWakeups * frac
                guard e > 0.001 || c > 0.05 else { continue }

                stretchEnergy += e

                var sCur = stretchAggs[norm.key] ?? CulpritAgg(bundleID: norm.bundleID)
                sCur.energy += e
                sCur.gpu += g
                sCur.cpu += c
                sCur.wakeups += w
                if sCur.bundleID == nil { sCur.bundleID = norm.bundleID }
                stretchAggs[norm.key] = sCur

                var wCur = windowAggs[norm.key] ?? CulpritAgg(bundleID: norm.bundleID)
                wCur.energy += e
                wCur.gpu += g
                wCur.cpu += c
                wCur.wakeups += w
                if wCur.bundleID == nil { wCur.bundleID = norm.bundleID }
                windowAggs[norm.key] = wCur
            }

            let stretchCulprits = buildCulpritItems(
                aggs: stretchAggs.mapValues { ($0.bundleID, $0.energy, $0.gpu, $0.cpu, $0.wakeups) },
                totalEnergy: stretchEnergy,
                limit: 3,
                minEnergy: 2.0,
                minCPU: 3.0,
                resolveKey: resolveKey
            )

            stretches.append(IdleStretch(
                start: Date(timeIntervalSince1970: rawS),
                end: Date(timeIntervalSince1970: effectiveEnd),
                startPercent: startPct,
                endPercent: endPct,
                totalEnergyJoules: stretchEnergy,
                topCulprits: stretchCulprits
            ))
            totalIdleSeconds += (effectiveEnd - rawS)
            totalIdleEnergy += stretchEnergy
        }

        let culprits = buildCulpritItems(
            aggs: windowAggs.mapValues { ($0.bundleID, $0.energy, $0.gpu, $0.cpu, $0.wakeups) },
            totalEnergy: totalIdleEnergy,
            limit: limit,
            minEnergy: 3.0,
            minCPU: 5.0,
            resolveKey: resolveKey
        )

        return IdleDrainReport(
            windowHours: windowHours,
            stretches: stretches.sorted { $0.start > $1.start },
            culprits: culprits,
            totalIdleHours: totalIdleSeconds / 3600.0,
            totalIdleEnergyJoules: totalIdleEnergy
        )
    }

    private static func buildCulpritItems(
        aggs: [String: (bundleID: String?, energy: Double, gpu: Double, cpu: Double, wakeups: Double)],
        totalEnergy: Double,
        limit: Int,
        minEnergy: Double,
        minCPU: Double,
        resolveKey: (String) -> (name: String, path: String?)
    ) -> [IdleCulpritItem] {
        guard totalEnergy > 0 else { return [] }
        return aggs
            .filter { $0.value.energy >= minEnergy || $0.value.cpu >= minCPU }
            .sorted { $0.value.energy > $1.value.energy }
            .prefix(limit)
            .map { key, v in
                let resolved = resolveKey(v.bundleID ?? key)
                let share = (v.energy / totalEnergy) * 100.0
                let tag: String?
                if v.wakeups >= 10_000 {
                    tag = "起床回数多"
                } else if v.energy >= 40.0 || v.cpu >= 60.0 {
                    tag = "高消費"
                } else if v.gpu >= 5.0 && (v.gpu / max(v.energy, 0.01)) >= 0.22 {
                    tag = "GPU使用"
                } else {
                    tag = nil
                }
                return IdleCulpritItem(
                    id: key,
                    bundleID: v.bundleID,
                    displayName: resolved.name,
                    appPath: resolved.path,
                    energyJoules: v.energy,
                    sharePercent: share,
                    cpuSeconds: v.cpu,
                    gpuJoules: v.gpu,
                    idleWakeups: v.wakeups,
                    tag: tag
                )
            }
    }

    private static func overlapFraction(
        rowStart: Double,
        rowEnd: Double,
        clipStart: Double,
        clipEnd: Double
    ) -> Double {
        let dur = rowEnd - rowStart
        if dur <= 0.001 {
            return (rowStart >= clipStart && rowStart <= clipEnd) ? 1.0 : 0.0
        }
        let ov = min(rowEnd, clipEnd) - max(rowStart, clipStart)
        guard ov > 0 else { return 0 }
        return min(1.0, ov / dur)
    }

    // MARK: - pmset -g log Fallback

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
}
