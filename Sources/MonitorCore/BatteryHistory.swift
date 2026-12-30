import Foundation

public final class BatteryHistory {
    public private(set) var samples: [BatterySample] = []
    public private(set) var error: String?
    private let url: URL
    private let ioQueue = DispatchQueue(label: "facet.monitor.batteryHistory.io", qos: .utility)
    private let stateLock = NSLock()
    private let encoder = JSONEncoder()
    private var canWrite = true
    private var lastPersistedDate: Date = .distantPast
    private var lastPersistedUptime: TimeInterval = -.infinity
    private var lastPersistedPercent: Int = -1
    private var lastPersistedCharging: Bool?
    private var dirty = false

    public init(url: URL) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            samples = try JSONDecoder().decode([BatterySample].self, from: Data(contentsOf: url))
                .filter { $0.level.isFinite && (0...1).contains($0.level) }.sorted { $0.date < $1.date }
            if let last = samples.last {
                lastPersistedDate = last.date
                lastPersistedPercent = Int((last.level * 100).rounded())
                lastPersistedCharging = last.charging
            }
        } catch {
            // Preserve the corrupt file under a backup name so future recording is not permanently locked out.
            let backup = url.appendingPathExtension("corrupt-\(UUID().uuidString)")
            if (try? FileManager.default.moveItem(at: url, to: backup)) != nil {
                self.error = "破損したバッテリー履歴を退避して初期化しました。"
                canWrite = true
            } else {
                self.error = "バッテリー履歴を読み込めません。既存ファイルは保護されています。"
                canWrite = false
            }
        }
    }

    public func record(_ sample: BatterySample) {
        guard sample.level.isFinite, (0...1).contains(sample.level) else { return }
        if let last = samples.last {
            let delta = sample.date.timeIntervalSince(last.date)
            if delta >= 0 {
                if delta < 60 { return }
                samples.append(sample)
            } else {
                // Backward clock step: check neighbor intervals around the insertion point
                // so a temporary clock rollback never defeats the 60s throttle.
                let idx = samples.firstIndex { $0.date > sample.date } ?? samples.endIndex
                if idx > 0 && abs(sample.date.timeIntervalSince(samples[idx - 1].date)) < 60 { return }
                if idx < samples.count && abs(samples[idx].date.timeIntervalSince(sample.date)) < 60 { return }
                samples.insert(sample, at: idx)
            }
        } else {
            samples.append(sample)
        }
        samples.removeAll { $0.date < sample.date.addingTimeInterval(-48 * 3600) }

        let pct = Int((sample.level * 100).rounded())
        let nowUptime = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        let stateChanged = (pct != lastPersistedPercent) || (sample.charging != lastPersistedCharging)
        let overdue = (nowUptime - lastPersistedUptime) >= 600
            || abs(sample.date.timeIntervalSince(lastPersistedDate)) >= 600
        stateLock.unlock()

        if stateChanged || overdue {
            persistAsync(referenceDate: sample.date, referenceSample: sample)
        } else {
            setDirty(true)
        }
    }

    /// Writes any buffered samples to disk synchronously (called on sleep and app shutdown).
    public func flush() {
        // Drain any in-flight async writes first so failed writes restore `dirty = true`.
        ioQueue.sync {}
        guard isDirty() else { return }
        persistSync(referenceDate: Date(), referenceSample: samples.last)
    }

    /// Merges historical macOS Powerlog / pmset samples with Facet's own recorded samples without duplicating close timestamps.
    /// Uses 90-second hash buckets for O(N + M) merging instead of linear O(N × M) scans.
    public func mergeBackfill(_ backfill: [BatterySample], now: Date = Date()) {
        guard !backfill.isEmpty else { return }
        let cutoff = now.addingTimeInterval(-48 * 3600)
        let bucketWidth = 90.0

        var merged = samples.filter { $0.date >= cutoff && $0.date <= now && $0.level.isFinite && (0...1).contains($0.level) }
        var byBucket: [Int: [Int]] = [:]
        byBucket.reserveCapacity(merged.count)
        for (idx, sample) in merged.enumerated() {
            let key = Int(floor(sample.date.timeIntervalSince1970 / bucketWidth))
            byBucket[key, default: []].append(idx)
        }

        var hasSubstantiveChange = false
        for candidate in backfill {
            guard candidate.date >= cutoff, candidate.date <= now,
                  candidate.level.isFinite, (0...1).contains(candidate.level) else { continue }
            let ts = candidate.date.timeIntervalSince1970
            let key = Int(floor(ts / bucketWidth))
            var matchedIdx: Int?
            outer: for neighbor in (key - 1)...(key + 1) {
                guard let indices = byBucket[neighbor] else { continue }
                for idx in indices where abs(merged[idx].date.timeIntervalSince1970 - ts) < bucketWidth {
                    matchedIdx = idx
                    break outer
                }
            }

            if let existingIdx = matchedIdx {
                if candidate.isSleep && !merged[existingIdx].isSleep && !merged[existingIdx].charging {
                    merged[existingIdx] = BatterySample(
                        date: merged[existingIdx].date,
                        level: merged[existingIdx].level,
                        charging: merged[existingIdx].charging,
                        isSleep: true
                    )
                    hasSubstantiveChange = true
                }
            } else {
                let newIdx = merged.count
                merged.append(candidate)
                byBucket[key, default: []].append(newIdx)
                hasSubstantiveChange = true
            }
        }
        merged.sort { $0.date < $1.date }
        guard merged != samples else { return }
        samples = merged
        // Only write to disk when new/refined samples arrived, not just when old 48h samples aged out.
        if hasSubstantiveChange {
            persistAsync(referenceDate: now, referenceSample: samples.last)
        } else {
            setDirty(true)
        }
    }

    private func isDirty() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dirty
    }

    private func setDirty(_ value: Bool) {
        stateLock.lock()
        dirty = value
        stateLock.unlock()
    }

    private func updatePersistedMarkers(referenceDate: Date, referenceSample: BatterySample?) {
        stateLock.lock()
        dirty = false
        lastPersistedDate = referenceDate
        lastPersistedUptime = ProcessInfo.processInfo.systemUptime
        if let ref = referenceSample ?? samples.last {
            lastPersistedPercent = Int((ref.level * 100).rounded())
            lastPersistedCharging = ref.charging
        }
        stateLock.unlock()
    }

    private func persistAsync(referenceDate: Date, referenceSample: BatterySample?) {
        guard canWrite else { return }
        let snapshot = samples
        let targetURL = url
        updatePersistedMarkers(referenceDate: referenceDate, referenceSample: referenceSample)
        ioQueue.async { [weak self] in
            guard let self else { return }
            if !self.writeSnapshot(snapshot, to: targetURL) {
                self.setDirty(true)
            }
        }
    }

    private func persistSync(referenceDate: Date, referenceSample: BatterySample?) {
        guard canWrite else { return }
        let snapshot = samples
        let targetURL = url
        updatePersistedMarkers(referenceDate: referenceDate, referenceSample: referenceSample)
        var ok = false
        ioQueue.sync {
            ok = self.writeSnapshot(snapshot, to: targetURL)
        }
        if !ok {
            setDirty(true)
        }
    }

    @discardableResult
    private func writeSnapshot(_ snapshot: [BatterySample], to targetURL: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(snapshot).write(to: targetURL, options: .atomic)
            return true
        } catch {
            NSLog("バッテリー履歴を保存できません: %@", error.localizedDescription)
            return false
        }
    }

    /// Apple System Settings–style 15-minute buckets that carry forward across macOS sleep DarkWake intervals (up to 3.5 hours)
    /// so sleeping hours render smoothly instead of sparse 1-hour gaps, while tagging sleep slots distinctly from active slots.
    public static func bucketsFilled(_ samples: [BatterySample], now: Date, interval: TimeInterval = 900) -> [BatteryBucket] {
        guard interval > 0 else { return [] }
        let sorted = samples
            .filter { $0.level.isFinite && (0...1).contains($0.level) && $0.date <= now }
            .sorted { $0.date < $1.date }
        guard !sorted.isEmpty else { return [] }

        let endSlot = Int(ceil(now.timeIntervalSince1970 / interval))
        let startSlot = endSlot - Int(86_400 / interval)

        // Direct bucket assignments
        var direct: [Int: BatterySample] = [:]
        for s in sorted where s.date.timeIntervalSince1970 >= Double(startSlot) * interval {
            let slot = Int(floor(s.date.timeIntervalSince1970 / interval))
            if slot >= startSlot && slot < endSlot {
                direct[slot] = s
            }
        }

        // Fill across consecutive recorded samples separated by <= 3.5 hours (12600s)
        var out: [BatteryBucket] = []
        let maxBridge: TimeInterval = 12_600
        var sampleIdx = 0

        for slot in startSlot..<endSlot {
            let slotStart = Double(slot) * interval
            let slotMid = slotStart + interval * 0.5

            if let exact = direct[slot] {
                out.append(BatteryBucket(
                    start: Date(timeIntervalSince1970: slotStart),
                    level: exact.level,
                    charging: exact.charging,
                    isSleep: exact.isSleep
                ))
                continue
            }

            // Advance sampleIdx to the last sample strictly before slotMid
            while sampleIdx + 1 < sorted.count && sorted[sampleIdx + 1].date.timeIntervalSince1970 <= slotMid {
                sampleIdx += 1
            }

            let prev = sorted[sampleIdx]
            let prevTs = prev.date.timeIntervalSince1970
            guard prevTs <= slotMid, sampleIdx + 1 < sorted.count else { continue }
            let next = sorted[sampleIdx + 1]
            let nextTs = next.date.timeIntervalSince1970
            let gap = nextTs - prevTs

            if gap > 0 && gap <= maxBridge {
                let t = (slotMid - prevTs) / gap
                let interpLevel = prev.level + (next.level - prev.level) * t
                let isSleepBridge = (!prev.charging && !next.charging) && (gap >= 1500 || prev.isSleep || next.isSleep)
                out.append(BatteryBucket(
                    start: Date(timeIntervalSince1970: slotStart),
                    level: min(1, max(0, interpLevel)),
                    charging: prev.charging && next.charging,
                    isSleep: isSleepBridge
                ))
            }
        }
        return out
    }

    /// Computes idle/sleep battery drain summary over the past 24 hours + attaches last charged info.
    public static func summarize(
        _ samples: [BatterySample],
        lastChargedDate: Date? = nil,
        lastChargedPercent: Int? = nil,
        now: Date = Date()
    ) -> BatterySummary {
        let cutoff = now.addingTimeInterval(-24 * 3600)
        let recent = samples
            .filter { $0.date >= cutoff && $0.date <= now && $0.level.isFinite && (0...1).contains($0.level) }
            .sorted { $0.date < $1.date }

        // Find the non-charging sleep stretch with the largest drain in the past 24 hours.
        // A run ends at the first non-sleep sample after it (the wake boundary): battery
        // samples are sparse during sleep, so the drop between the last sleep-tagged
        // sample and the wake observation is usually where most of the drain sits.
        // Counting only sleep-tagged samples discards exactly that drop. Sleep samples
        // separated by long gaps stay in the same run for the same reason — no awake
        // or charging sample intervened.
        var bestStart = now
        var bestDuration: TimeInterval = 0
        var bestDrainPct: Int = 0
        var bestDrainRaw: Double?

        var runStart: BatterySample?
        var runLastSleep: BatterySample?
        // First non-sleep sample after a run, held instead of committing at once:
        // a single isolated non-sleep point can sit inside one night (the Powerlog
        // sleep tag is hour-bucketed, so an hour with a brief screen-on flips its
        // sample to non-sleep). If sleep resumes right after it, the night was
        // never really interrupted and the run continues across it.
        var pendingEnd: BatterySample?

        func commitRun(end: BatterySample?) {
            guard let start = runStart, let lastSleep = runLastSleep else {
                runStart = nil
                runLastSleep = nil
                pendingEnd = nil
                return
            }
            let endSample = end ?? lastSleep
            let dur = endSample.date.timeIntervalSince(start.date)
            if dur >= 1800 { // at least 30 min of idle/sleep
                let drainRaw = (start.level - endSample.level) * 100.0
                if bestDrainRaw == nil || drainRaw > bestDrainRaw! || (drainRaw == bestDrainRaw! && dur > bestDuration) {
                    bestDrainRaw = drainRaw
                    bestStart = start.date
                    bestDuration = dur
                    bestDrainPct = max(0, Int(drainRaw.rounded()))
                }
            }
            runStart = nil
            runLastSleep = nil
            pendingEnd = nil
        }

        for s in recent {
            if s.charging {
                // A held wake point ends the run before charging is considered:
                // the Mac woke first, then was plugged in.
                if let pending = pendingEnd {
                    commitRun(end: pending)
                }
                // The first charging sample after a run is the plug-in observation:
                // use it as the run's end while its level has not risen yet, so the
                // drop up to plug-in is counted. Once the level has risen, fall back
                // to the last sleep sample so charged-back level is never counted.
                let end: BatterySample? = (runLastSleep.map { s.level <= $0.level } ?? false) ? s : nil
                commitRun(end: end)
                continue
            }
            if s.isSleep {
                if let pending = pendingEnd, let lastSleep = runLastSleep {
                    // Bridge a single non-sleep point when sleep resumes within
                    // one backfill bucket (plus slack) and the level kept falling
                    // across it. Anything else was a real wake: commit at the
                    // held point, which is the wake boundary.
                    let bridged = s.date.timeIntervalSince(pending.date) <= 5400
                        && pending.level <= lastSleep.level
                        && s.level <= pending.level
                    if bridged {
                        pendingEnd = nil
                    } else {
                        commitRun(end: pending)
                    }
                }
                if runStart == nil {
                    runStart = s
                }
                runLastSleep = s
            } else if runStart != nil {
                if pendingEnd == nil {
                    pendingEnd = s
                } else {
                    // A second awake sample: the held point was a real wake.
                    commitRun(end: pendingEnd)
                }
            }
        }
        if let pending = pendingEnd {
            commitRun(end: pending)
        } else {
            commitRun(end: nil)
        }

        if let bestDrainRaw {
            let hours = bestDuration / 3600.0
            let rate = max(0, bestDrainRaw) / hours
            let rating: String
            if rate <= 0.5 {
                rating = "良好"
            } else if rate <= 1.2 {
                rating = "標準"
            } else {
                let points = recent.filter { $0.date >= bestStart && $0.date <= bestStart.addingTimeInterval(bestDuration) }
                    .map { (time: $0.date.timeIntervalSince1970, level: $0.level * 100) }
                let fractional = points.contains { abs($0.level.rounded() - $0.level) > 0.001 }
                rating = DrainEvidence.elevated(hours: hours, drop: bestDrainRaw,
                    sustained: DrainEvidence.sustained(points), resolution: fractional ? 0.1 : 1) ? "やや高め" : "判定保留"
            }
            return BatterySummary(
                lastChargedDate: lastChargedDate,
                lastChargedPercent: lastChargedPercent,
                sleepDrainPercent: bestDrainPct,
                sleepDurationHours: hours,
                sleepDrainPerHour: rate,
                sleepRatingLabel: rating
            )
        }

        return BatterySummary(
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent
        )
    }
}
