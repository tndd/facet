import Foundation

// MARK: - Foreground Power Rates, App Energy Attribution & Idle Culprit Analysis

extension PowerlogReader {
    /// Computes active foreground power intensity (average Watts = foreground Joules / foreground Seconds)
    /// by prorating Coalition rows strictly against each app's own foreground screen-on intervals.
    public static func computeForegroundPowerRates(
        foregroundIntervalsByBundle: [String: [(Double, Double)]],
        coalitionRows: [CoalitionIntervalRow],
        minForegroundSeconds: Double = 180.0,
        limit: Int = 12,
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> [AppPowerRateItem] {
        var fgSeconds: [String: Double] = [:]
        var sortedFgIntervals: [String: [(Double, Double)]] = [:]
        for (bid, ivs) in foregroundIntervalsByBundle {
            let secs = ivs.reduce(0.0) { $0 + max(0, $1.1 - $1.0) }
            if secs >= minForegroundSeconds {
                fgSeconds[bid] = secs
                sortedFgIntervals[bid] = ivs.sorted { $0.0 < $1.0 }
            }
        }
        guard !fgSeconds.isEmpty else { return [] }

        struct FgAgg {
            var energy: Double = 0
            var gpu: Double = 0
            var cpu: Double = 0
        }
        var aggs: [String: FgAgg] = [:]
        var cursorByBundle: [String: Int] = [:]
        let sortedCoalition = coalitionRows.sorted { $0.start < $1.start }

        for row in sortedCoalition {
            let bid: String
            if let direct = row.bundleID, !direct.isEmpty {
                bid = direct
            } else if let norm = normalizeProcessKey(bundleID: nil, launchdName: row.launchdName)?.bundleID {
                bid = norm
            } else {
                continue
            }
            guard fgSeconds[bid] != nil,
                  let ivs = sortedFgIntervals[bid] else { continue }
            let dur = row.end - row.start
            guard dur > 0.001 else { continue }

            var idx = cursorByBundle[bid] ?? 0
            while idx < ivs.count && ivs[idx].1 <= row.start {
                idx += 1
            }
            cursorByBundle[bid] = idx

            var ovTotal = 0.0
            var j = idx
            while j < ivs.count && ivs[j].0 < row.end {
                let ov = min(row.end, ivs[j].1) - max(row.start, ivs[j].0)
                if ov > 0 { ovTotal += ov }
                j += 1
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
        analyzeIdleStretchesWithBundleMap(
            screenOffIntervals: screenOffIntervals,
            batteryPoints: batteryPoints,
            coalitionRows: coalitionRows,
            windowHours: windowHours,
            limit: limit,
            resolveKey: resolveKey
        ).report
    }

    internal static func analyzeIdleStretchesWithBundleMap(
        screenOffIntervals: [(Double, Double)],
        batteryPoints: [(ts: Double, level: Int, charging: Bool)],
        coalitionRows: [CoalitionIntervalRow],
        windowHours: Double,
        limit: Int = 8,
        resolveKey: (String) -> (name: String, path: String?)
    ) -> (report: IdleDrainReport, idleByBundle: [String: (energy: Double, cpu: Double, wakeups: Double)]) {
        let minStretchSeconds: Double = 1800.0 // 30 minutes
        let sortedBattery = batteryPoints.sorted { $0.ts < $1.ts }
        let sortedCoalition = coalitionRows.sorted { $0.start < $1.start }
        let sortedScreenOff = screenOffIntervals.sorted { $0.0 < $1.0 }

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
        var coalCursor = 0

        for (rawS, rawE) in sortedScreenOff {
            guard rawE - rawS >= minStretchSeconds else { continue }

            // Use the most recent known charging state at or before rawS (no tight 300s cap)
            // so AC-powered sleep with sparse BatteryUI logs is never misclassified as battery drain.
            let latestKnownBeforeStart = sortedBattery.last { $0.ts <= rawS }
            let startSample = sortedBattery.last { $0.ts <= rawS && $0.ts >= rawS - 300 }
                ?? sortedBattery.first { $0.ts > rawS && $0.ts <= rawS + 300 }
            if startSample?.charging == true || (startSample == nil && latestKnownBeforeStart?.charging == true) {
                continue
            }

            let firstCharge = sortedBattery.first { $0.ts > rawS && $0.ts <= rawE && $0.charging }
            let effectiveEnd = firstCharge?.ts ?? rawE
            guard effectiveEnd - rawS >= minStretchSeconds else { continue }

            let before = sortedBattery.last { $0.ts <= effectiveEnd && $0.ts >= effectiveEnd - 300 && !$0.charging }
            let after = firstCharge == nil ? sortedBattery.first { $0.ts > rawE && $0.ts <= rawE + 180 } : nil
            let endSample = [before, after].compactMap { $0 }.filter { !$0.charging }
                .min { abs($0.ts - effectiveEnd) < abs($1.ts - effectiveEnd) }
            let startPct = startSample?.level
            let endPct = endSample?.level

            var stretchAggs: [String: CulpritAgg] = [:]
            var stretchEnergy: Double = 0

            while coalCursor < sortedCoalition.count && sortedCoalition[coalCursor].end < rawS {
                coalCursor += 1
            }
            var idx = coalCursor
            while idx < sortedCoalition.count && sortedCoalition[idx].start <= effectiveEnd {
                let row = sortedCoalition[idx]
                idx += 1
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
                topCulprits: stretchCulprits,
                sustainedDrop: DrainEvidence.sustained(sortedBattery.compactMap { sample in
                    guard let startSample, let endSample, sample.ts >= startSample.ts,
                          sample.ts <= endSample.ts, !sample.charging else { return nil }
                    return (sample.ts, Double(sample.level))
                })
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

        // Return full untruncated per-bundle idle map so top apps never lose their idle tags
        // when background daemons fill the top-8 culprits list.
        var idleByBundle: [String: (energy: Double, cpu: Double, wakeups: Double)] = [:]
        for (_, agg) in windowAggs {
            guard let bid = agg.bundleID else { continue }
            if let existing = idleByBundle[bid] {
                idleByBundle[bid] = (
                    existing.energy + agg.energy,
                    existing.cpu + agg.cpu,
                    existing.wakeups + agg.wakeups
                )
            } else {
                idleByBundle[bid] = (agg.energy, agg.cpu, agg.wakeups)
            }
        }

        let report = IdleDrainReport(
            windowHours: windowHours,
            stretches: stretches.sorted { $0.start > $1.start },
            culprits: culprits,
            totalIdleHours: totalIdleSeconds / 3600.0,
            totalIdleEnergyJoules: totalIdleEnergy
        )
        return (report, idleByBundle)
    }

    public static func fixedBatteryReport(
        selected: IdleDrainReport, now: Double, initialBacklight: Bool?, events: [BacklightEvent],
        points: [(ts: Double, level: Int, charging: Bool)], rows: [CoalitionIntervalRow],
        limit: Int, resolve: (String) -> (name: String, path: String?)
    ) -> IdleDrainReport {
        if selected.windowHours == 24 { return selected }
        let intervals = initialBacklight != nil || !events.isEmpty ? buildBacklightIntervals(
            events: events, windowStart: now - 86400, windowEnd: now,
            initialActive: initialBacklight ?? false, wantActive: false) : []
        return analyzeIdleStretches(
            screenOffIntervals: intervals, batteryPoints: points, coalitionRows: rows,
            windowHours: 24, limit: limit, resolveKey: resolve)
    }

    internal static func readEnergyAndIdleFromDB(
        db: SQLiteSnapshotReader,
        offset: Double,
        hours: Double,
        limit: Int,
        now: Date,
        initialBacklight: Bool?,
        backlightEvents: [BacklightEvent],
        allBatteryRows: [RawBatteryUIRow],
        resolveBundle: (String) -> (name: String, path: String?)
    ) -> (EnergyBreakdownResult, IdleDrainReport, [AppPowerRateItem], IdleDrainReport) {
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

        let sharedStart = min(windowStart, nowTs - 86400)
        let allRows = readCoalitionRows(
            db: db,
            offset: offset,
            windowStart: sharedStart,
            windowEnd: nowTs
        )
        let coalitionRows = hours >= 24 ? allRows : allRows.filter { $0.end >= windowStart }

        let powerRates = computeForegroundPowerRates(
            foregroundIntervalsByBundle: fgIntervalsByBundle,
            coalitionRows: coalitionRows,
            minForegroundSeconds: 180.0,
            limit: max(limit, 12),
            resolveBundle: resolveBundle
        )

        // Reuse the already-queried BatteryUI rows instead of issuing a second SQLite query
        let batteryWindowStart = sharedStart - 3600.0
        let batteryPoints: [(ts: Double, level: Int, charging: Bool)] = allBatteryRows.compactMap { row in
            guard row.ts >= batteryWindowStart else { return nil }
            return (ts: row.ts, level: Int(row.levelPercent.rounded()), charging: row.charging)
        }

        let (idleReport, idleByBundle) = analyzeIdleStretchesWithBundleMap(
            screenOffIntervals: screenOffIntervals,
            batteryPoints: batteryPoints,
            coalitionRows: coalitionRows,
            windowHours: hours,
            limit: limit,
            resolveKey: resolveBundle
        )

        let rowsFor24h = hours > 24 ? allRows.filter { $0.end >= nowTs - 86400 } : allRows
        let batteryIdleReport = fixedBatteryReport(selected: idleReport, now: nowTs,
            initialBacklight: initialBacklight, events: backlightEvents, points: batteryPoints,
            rows: rowsFor24h, limit: limit, resolve: resolveBundle)

        struct AppAgg {
            var energy: Double = 0
            var gpu: Double = 0
            var cpu: Double = 0
        }
        var appAggs: [String: AppAgg] = [:]

        for row in coalitionRows {
            let bid: String
            if let direct = row.bundleID, !direct.isEmpty {
                bid = direct
            } else if let norm = normalizeProcessKey(bundleID: nil, launchdName: row.launchdName)?.bundleID {
                bid = norm
            } else {
                continue
            }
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
            return (EnergyBreakdownResult(items: [], totalJoules: 0, windowHours: hours), idleReport, powerRates, batteryIdleReport)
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
                tag = "画面オフ中も稼働"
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

        return (EnergyBreakdownResult(items: items, totalJoules: totalJ, windowHours: hours), idleReport, powerRates, batteryIdleReport)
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
                    tag = "CPU復帰多数"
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
}
