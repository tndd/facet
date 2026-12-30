import Foundation

/// Reads read-only macOS battery, display-on, frontmost-app, and per-app coalition energy history
/// from `/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL` (including `-wal` updates)
/// with a graceful `pmset -g log` fallback.
///
/// Implementation is split across focused files:
/// - `PowerlogQueries.swift`: single-pass SQLite reads
/// - `PowerlogIntervalMath.swift`: backlight/frontmost interval & bucketing math
/// - `PowerlogEnergyAnalyzer.swift`: app energy, foreground power rates & idle culprits
/// - `PowerlogDrainSlopeAnalyzer.swift`: 30-day OLS discharge slope & personal baseline
/// - `PmsetLogParser.swift`: shared `pmset -g log` fallback parser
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
        public let batteryIdleReport: IdleDrainReport
        public let powerRates: [AppPowerRateItem]
        public let slopeStats: BatteryDrainSlopeStats?

        public init(
            battery: BatteryBackfillResult?,
            energy: EnergyBreakdownResult,
            idleReport: IdleDrainReport,
            batteryIdleReport: IdleDrainReport? = nil,
            powerRates: [AppPowerRateItem] = [],
            slopeStats: BatteryDrainSlopeStats? = nil
        ) {
            self.battery = battery
            self.energy = energy
            self.idleReport = idleReport
            self.batteryIdleReport = batteryIdleReport ?? (idleReport.windowHours == 24 ? idleReport : IdleDrainReport(windowHours: 24))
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

    // MARK: - Unified Dashboard Snapshot (Single WAL Snapshot + File Stamp Cache + Single BatteryUI Scan)

    private struct FileFingerprint: Equatable {
        let dbInode: UInt64
        let dbSize: UInt64
        let dbMtime: TimeInterval
        let walSize: UInt64
        let walMtime: TimeInterval

        static func capture(path: String) -> FileFingerprint? {
            let fm = FileManager.default
            guard let dbAttrs = try? fm.attributesOfItem(atPath: path) else { return nil }
            let dbInode = (dbAttrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let dbSize = (dbAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let dbMtime = (dbAttrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let walAttrs = try? fm.attributesOfItem(atPath: path + "-wal")
            let walSize = (walAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
            let walMtime = (walAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return FileFingerprint(dbInode: dbInode, dbSize: dbSize, dbMtime: dbMtime, walSize: walSize, walMtime: walMtime)
        }
    }

    private struct SnapshotCacheEntry {
        let fingerprint: FileFingerprint
        let includeBatteryBackfill: Bool
        let energyHours: Double
        let limit: Int
        let capturedAt: TimeInterval
        let snapshot: DashboardSnapshot
    }

    private static let cacheLock = NSLock()
    private static var lastSnapshotCache: SnapshotCacheEntry?
    private static var cachedSlopeStats: (capturedAt: TimeInterval, fingerprint: FileFingerprint, stats: BatteryDrainSlopeStats)?

    public static func readDashboardSnapshot(
        includeBatteryBackfill: Bool = true,
        energyHours: Double = 24.0,
        limit: Int = 8,
        now: Date = Date(),
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> DashboardSnapshot {
        let nowTs = now.timeIntervalSince1970
        let fp = FileFingerprint.capture(path: powerlogPath)
        if let fp {
            cacheLock.lock()
            if let entry = lastSnapshotCache,
               entry.fingerprint == fp,
               entry.energyHours == energyHours,
               entry.limit == limit,
               (!includeBatteryBackfill || entry.includeBatteryBackfill),
               abs(nowTs - entry.capturedAt) < 120.0 {
                let cached = entry.snapshot
                cacheLock.unlock()
                if !includeBatteryBackfill && (cached.battery != nil || cached.slopeStats != nil) {
                    return DashboardSnapshot(
                        battery: nil,
                        energy: cached.energy,
                        idleReport: cached.idleReport,
                        batteryIdleReport: cached.batteryIdleReport,
                        powerRates: cached.powerRates,
                        slopeStats: nil
                    )
                }
                return cached
            }
            cacheLock.unlock()
        }

        guard let db = SQLiteSnapshotReader(path: powerlogPath, includeWAL: true) else {
            let fallbackBattery = includeBatteryBackfill ? readBatteryFromPmsetLog(now: now, hours: 36.0) : nil
            return DashboardSnapshot(
                battery: fallbackBattery,
                energy: EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: energyHours),
                idleReport: IdleDrainReport(windowHours: energyHours)
            )
        }

        let offset = readTimeOffset(db: db)
        let windowSpan = max(36.0, energyHours)
        let backlightWindowStart = nowTs - windowSpan * 3600.0
        let (initialBacklight, backlightEvents) = readBacklightEvents(
            db: db,
            offset: offset,
            windowStart: backlightWindowStart,
            windowEnd: nowTs
        )

        var reusedSlope: BatteryDrainSlopeStats?
        if includeBatteryBackfill, let fp {
            cacheLock.lock()
            // Require matching file fingerprint AND bounded time delta so charging/wake updates
            // immediately refresh live slope stats and backward clock steps never pin stale data.
            if let cached = cachedSlopeStats,
               cached.fingerprint == fp && abs(nowTs - cached.capturedAt) < 120.0 {
                reusedSlope = cached.stats
            }
            cacheLock.unlock()
        }

        // Only scan 30 days of BatteryUI when 30-day drain slope actually needs recomputation;
        // otherwise scan the smaller 14d (last-charged) or energyHours window.
        let maxBatteryLookbackSeconds: Double
        if includeBatteryBackfill {
            let baseLookback = reusedSlope == nil ? (30.0 * 86_400.0) : (14.0 * 86_400.0)
            maxBatteryLookbackSeconds = max(baseLookback, (max(24, energyHours) + 1.0) * 3600.0)
        } else {
            maxBatteryLookbackSeconds = (max(24, energyHours) + 1.0) * 3600.0
        }
        let allBatteryRows = readBatteryUIRows(
            db: db,
            offset: offset,
            windowStart: nowTs - maxBatteryLookbackSeconds,
            windowEnd: nowTs
        )

        let battery: BatteryBackfillResult?
        if includeBatteryBackfill {
            let plBattery = buildBatteryBackfill(
                db: db,
                offset: offset,
                now: now,
                hours: 36.0,
                allBatteryRows: allBatteryRows,
                initialBacklight: initialBacklight,
                backlightEvents: backlightEvents
            )
            battery = !plBattery.samples.isEmpty ? plBattery : readBatteryFromPmsetLog(now: now, hours: 36.0)
        } else {
            battery = nil
        }

        let (energy, idleReport, powerRates, batteryIdleReport) = readEnergyAndIdleFromDB(
            db: db,
            offset: offset,
            hours: energyHours,
            limit: limit,
            now: now,
            initialBacklight: initialBacklight,
            backlightEvents: backlightEvents,
            allBatteryRows: allBatteryRows,
            resolveBundle: resolveBundle
        )

        let slopeStats: BatteryDrainSlopeStats?
        if includeBatteryBackfill {
            if let reusedSlope {
                slopeStats = reusedSlope
            } else {
                let slopePoints = allBatteryRows.map { (ts: $0.ts, level: $0.levelPercent, charging: $0.charging) }
                let computed = computeDrainSlopeStats(points: slopePoints, now: now)
                slopeStats = computed
                if let fp {
                    cacheLock.lock()
                    cachedSlopeStats = (nowTs, fp, computed)
                    cacheLock.unlock()
                }
            }
        } else {
            slopeStats = nil
        }

        let result = DashboardSnapshot(
            battery: battery,
            energy: energy,
            idleReport: idleReport,
            batteryIdleReport: batteryIdleReport,
            powerRates: powerRates,
            slopeStats: slopeStats
        )
        if let fp {
            cacheLock.lock()
            lastSnapshotCache = SnapshotCacheEntry(
                fingerprint: fp,
                includeBatteryBackfill: includeBatteryBackfill,
                energyHours: energyHours,
                limit: limit,
                capturedAt: nowTs,
                snapshot: result
            )
            cacheLock.unlock()
        }
        return result
    }

    // MARK: - Standalone Battery Backfill (Preserved for Tests)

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
            let lookback = max(hours * 3600.0, 14.0 * 86_400.0)
            let allRows = readBatteryUIRows(
                db: db,
                offset: offset,
                windowStart: nowTs - lookback,
                windowEnd: nowTs
            )
            let result = buildBatteryBackfill(
                db: db,
                offset: offset,
                now: now,
                hours: hours,
                allBatteryRows: allRows,
                initialBacklight: initialBL,
                backlightEvents: blEvents
            )
            if !result.samples.isEmpty {
                return result
            }
        }
        return readBatteryFromPmsetLog(now: now, hours: hours)
    }

    // MARK: - Battery Backfill Construction (Slices In-Memory BatteryUI Rows)

    private static func buildBatteryBackfill(
        db: SQLiteSnapshotReader,
        offset: Double,
        now: Date,
        hours: Double,
        allBatteryRows: [RawBatteryUIRow],
        initialBacklight: Bool?,
        backlightEvents: [BacklightEvent]
    ) -> BatteryBackfillResult {
        let nowTs = now.timeIntervalSince1970
        let cutoff = nowTs - hours * 3600.0
        let rawRows = allBatteryRows.filter { $0.ts >= cutoff }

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
            aggregateScreenOnByHour = readAggregateScreenOn(db: db, offset: offset, nowTs: nowTs)
            screenOnBuckets = aggregateScreenOnByHour
                .sorted { $0.key < $1.key }
                .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
            screenOffIntervals = []
        }

        let currentHourKey = Int(floor(nowTs / 3600.0))
        let hasAggregateScreenOn = !aggregateScreenOnByHour.isEmpty

        var samples: [BatterySample] = []
        samples.reserveCapacity(rawRows.count)
        var offCursor = 0
        for i in 0..<rawRows.count {
            let row = rawRows[i]
            let prevGap = i > 0 ? (row.ts - rawRows[i - 1].ts) : 0
            let nextGap = (i + 1 < rawRows.count) ? (rawRows[i + 1].ts - row.ts) : 0
            let hourKey = Int(floor(row.ts / 3600.0))

            let isSleep: Bool
            if row.charging {
                isSleep = false
            } else if hasBacklight {
                while offCursor < screenOffIntervals.count && screenOffIntervals[offCursor].1 <= row.ts {
                    offCursor += 1
                }
                isSleep = offCursor < screenOffIntervals.count
                    && row.ts >= screenOffIntervals[offCursor].0
                    && row.ts < screenOffIntervals[offCursor].1
            } else if hasAggregateScreenOn && hourKey < currentHourKey {
                let minsOn = aggregateScreenOnByHour[hourKey] ?? 0
                isSleep = (minsOn < 1.0)
            } else {
                isSleep = (prevGap >= 1500 || nextGap >= 1500)
            }

            samples.append(BatterySample(
                date: Date(timeIntervalSince1970: row.ts),
                level: row.levelPercent / 100.0,
                charging: row.charging,
                isSleep: isSleep
            ))
        }

        // Last charged timestamp & level within past 14 days — derived in-memory from single BatteryUI scan
        let lastChargeCutoff = nowTs - 14.0 * 86_400.0
        var lastChargedDate: Date?
        var lastChargedPercent: Int?
        for row in allBatteryRows.reversed() {
            guard row.ts >= lastChargeCutoff else { break }
            if row.charging {
                lastChargedDate = Date(timeIntervalSince1970: row.ts)
                lastChargedPercent = Int(row.levelPercent.rounded())
                break
            }
        }

        return BatteryBackfillResult(
            samples: samples,
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent,
            screenOnHours: screenOnBuckets
        )
    }
}
