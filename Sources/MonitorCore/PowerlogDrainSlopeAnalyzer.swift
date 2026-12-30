import Foundation

// MARK: - 30-Day Statistical Active Discharge Slope (OLS %/hr)

extension PowerlogReader {
    /// Segments 30-day BatteryUI history into continuous active discharge sessions (gap <= 15 min, non-charging)
    /// and computes both the latest active discharge slope (OLS %/hr) and personal P25/Median/P75/P90 baseline.
    public static func computeDrainSlopeStats(
        points: [(ts: Double, level: Double, charging: Bool)],
        now: Date = Date()
    ) -> BatteryDrainSlopeStats {
        let sorted = points.sorted { $0.ts < $1.ts }
        guard sorted.count >= 2 else { return BatteryDrainSlopeStats() }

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

        func olsSlopePerHour(_ pts: ArraySlice<(ts: Double, level: Double)>) -> Double? {
            guard pts.count >= 2, let first = pts.first else { return nil }
            let t0 = first.ts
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
            guard durH >= 0.30 else { continue }

            var i = 0
            while i < session.count {
                var j = i
                while j + 1 < session.count && (session[j].ts - session[i].ts) < 2700.0 {
                    j += 1
                }
                let subDurH = (session[j].ts - session[i].ts) / 3600.0
                if subDurH >= 0.35, let rate = olsSlopePerHour(session[i...j]) {
                    if rate >= 2.0 && rate <= 60.0 {
                        windowRates.append(rate)
                    }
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

            if last.ts >= cutoff24h {
                let tailCut = last.ts - 3600.0
                let tailIdx = session.firstIndex { $0.ts >= tailCut } ?? session.startIndex
                let tailSlice = session[tailIdx...]
                let evalSlice = (tailSlice.count >= 3 && (last.ts - tailSlice.first!.ts) >= 1080.0) ? tailSlice : session[...]
                if let r = olsSlopePerHour(evalSlice), r >= 0.5 && r <= 60.0 {
                    latestRecent = (rate: r, start: evalSlice.first!.ts, end: last.ts)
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
}
