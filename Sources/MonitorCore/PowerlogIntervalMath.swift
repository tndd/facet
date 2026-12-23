import Foundation

// MARK: - Pure Interval & Bucketing Math (Unit-Tested)

extension PowerlogReader {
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

    internal static func overlapFraction(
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
}
