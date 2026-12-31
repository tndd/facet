import Foundation

// MARK: - Alfred-Style Recency & Query-Latch Ranking Store

public struct FrecencyRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var lastUsed: TimeInterval
    /// Rolling recent timestamps (capped to last 20) so ranking reflects recent usage, not lifetime totals.
    public var recentTimestamps: [TimeInterval]

    public init(count: Int, lastUsed: TimeInterval, recentTimestamps: [TimeInterval]? = nil) {
        self.count = count
        self.lastUsed = lastUsed
        self.recentTimestamps = recentTimestamps ?? [lastUsed]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = try c.decode(Int.self, forKey: .count)
        lastUsed = try c.decode(TimeInterval.self, forKey: .lastUsed)
        recentTimestamps = try c.decodeIfPresent([TimeInterval].self, forKey: .recentTimestamps) ?? [lastUsed]
    }
}

public struct QueryLatchEntry: Codable, Equatable, Sendable {
    public let query: String
    public let itemID: String
    public var lastUsed: TimeInterval

    public init(query: String, itemID: String, lastUsed: TimeInterval) {
        self.query = query
        self.itemID = itemID
        self.lastUsed = lastUsed
    }
}

private struct PersistedRankingState: Codable {
    var records: [String: FrecencyRecord]
    var latches: [QueryLatchEntry]
}

public final class FrecencyStore {
    private static let maxRecords = 200
    private static let maxRecentTimestamps = 20
    private static let maxLatches = 200
    private static let recencyWindowSeconds: TimeInterval = 30 * 86_400

    private var records: [String: FrecencyRecord] = [:]
    private var latches: [QueryLatchEntry] = []
    private let fileURL: URL?
    private var dirty = false
    public private(set) var persistenceFailed = false
    private var readBlocked = false

    public init(url: URL? = nil) {
        self.fileURL = url
        load()
    }

    public func recordUse(id: String, query rawQuery: String = "", now: Date = Date()) {
        let ts = now.timeIntervalSince1970
        let cutoff = ts - Self.recencyWindowSeconds

        if var existing = records[id] {
            existing.count += 1
            existing.lastUsed = ts
            var recent = existing.recentTimestamps.filter { $0 >= cutoff }
            recent.append(ts)
            if recent.count > Self.maxRecentTimestamps {
                recent.removeFirst(recent.count - Self.maxRecentTimestamps)
            }
            existing.recentTimestamps = recent
            records[id] = existing
        } else {
            records[id] = FrecencyRecord(count: 1, lastUsed: ts, recentTimestamps: [ts])
        }

        // Keep global map bounded to most recently used entries
        if records.count > Self.maxRecords + 50 {
            let trimmed = records.sorted { $0.value.lastUsed > $1.value.lastUsed }.prefix(Self.maxRecords)
            records = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        // Alfred-style query latching: remember which item was most recently chosen for this query.
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            latches.removeAll { $0.query == q && $0.itemID == id }
            latches.insert(QueryLatchEntry(query: q, itemID: id, lastUsed: ts), at: 0)
            if latches.count > Self.maxLatches {
                latches.removeLast(latches.count - Self.maxLatches)
            }
        }

        dirty = true
    }

    /// Computes an Alfred-style ranking bonus combining:
    /// 1. Exact/prefix query latch (recency-ordered, NOT cumulative — switching your choice takes effect immediately)
    /// 2. Rolling recent usage (30-day window + strong recency decay so recent apps naturally beat unused prefix matches)
    public func bonus(for id: String, query rawQuery: String = "", now: Date = Date()) -> Int {
        let ts = now.timeIntervalSince1970
        var total = globalRecencyBonus(for: id, nowTS: ts)

        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            total += queryLatchBonus(for: id, query: q, nowTS: ts)
        }
        return total
    }

    /// Returns recently opened file/folder paths tracked in FrecencyStore, ordered most-recent first.
    /// Used for 0ms Alfred-style Knowledge hints while Spotlight queries run in the background.
    public func knownFilePaths(limit: Int = 64) -> [(path: String, lastUsed: Date)] {
        let prefix = "file:"
        return records
            .compactMap { key, rec -> (path: String, lastUsed: TimeInterval)? in
                guard key.hasPrefix(prefix) else { return nil }
                return (String(key.dropFirst(prefix.count)), rec.lastUsed)
            }
            .sorted { $0.lastUsed > $1.lastUsed }
            .prefix(limit)
            .map { ($0.path, Date(timeIntervalSince1970: $0.lastUsed)) }
    }

    private func globalRecencyBonus(for id: String, nowTS: TimeInterval) -> Int {
        guard let rec = records[id] else { return 0 }
        let ageHours = max(0, (nowTS - rec.lastUsed) / 3600.0)
        // Recency dominates so recently used apps (e.g. Chrome) naturally beat unused prefix matches (e.g. Chess)
        let recencyScore: Double
        if ageHours < 2.0 {
            recencyScore = 460
        } else if ageHours < 24.0 {
            recencyScore = 360
        } else if ageHours < 24.0 * 7.0 {
            recencyScore = 240
        } else if ageHours < 24.0 * 30.0 {
            recencyScore = 120
        } else {
            recencyScore = 30
        }

        // Only count launches inside the rolling 30-day window (not lifetime cumulative count)
        let cutoff = nowTS - Self.recencyWindowSeconds
        let recentCount = rec.recentTimestamps.reduce(0) { $0 + ($1 >= cutoff ? 1 : 0) }
        let recentBonus = min(140.0, log2(Double(recentCount) + 1.0) * 35.0)
        return Int((recencyScore + recentBonus).rounded())
    }

    private func queryLatchBonus(for id: String, query q: String, nowTS: TimeInterval) -> Int {
        var best = 0
        // Latches are kept newest-first; only the most recent choice for a matching query gets the top slot boost.
        var seenExactQuery = false
        for (idx, latch) in latches.enumerated() {
            if latch.query == q {
                if !seenExactQuery {
                    seenExactQuery = true
                    if latch.itemID == id {
                        let decay = latchDecay(ageHours: max(0, (nowTS - latch.lastUsed) / 3600.0))
                        let freshTieBreak = max(0, 60 - idx)
                        best = max(best, Int((900.0 * decay).rounded()) + freshTieBreak)
                    }
                } else if latch.itemID == id {
                    let decay = latchDecay(ageHours: max(0, (nowTS - latch.lastUsed) / 3600.0))
                    best = max(best, Int((320.0 * decay).rounded()))
                }
            } else if latch.itemID == id && (latch.query.hasPrefix(q) || q.hasPrefix(latch.query)) {
                let decay = latchDecay(ageHours: max(0, (nowTS - latch.lastUsed) / 3600.0))
                let recencyTieBreak = max(0, 40 - min(idx, 40))
                best = max(best, Int((420.0 * decay).rounded()) + recencyTieBreak)
            }
        }
        return best
    }

    private func latchDecay(ageHours: Double) -> Double {
        if ageHours < 24.0 { return 1.0 }
        if ageHours < 24.0 * 7.0 { return 0.85 }
        if ageHours < 24.0 * 30.0 { return 0.65 }
        return 0.4
    }

    public func flush() {
        guard dirty, let fileURL else { return }
        guard !readBlocked else { return }
        do {
            try AtomicJSONStore.write(PersistedRankingState(records: records, latches: latches), to: fileURL)
            dirty = false
            persistenceFailed = false
        } catch {
            persistenceFailed = true
            NSLog("履歴の保存失敗 (%ld)", (error as NSError).code)
        }
    }

    private func load() {
        guard let fileURL else { return }
        let data: Data
        do {
            guard let value = try AtomicJSONStore.read(fileURL) else { return }
            data = value
        } catch {
            readBlocked = true
            persistenceFailed = true
            return
        }
        if let state = try? JSONDecoder().decode(PersistedRankingState.self, from: data) {
            records = state.records
            latches = state.latches
            return
        }
        // Backward-compatible load for legacy `[String: FrecencyRecord]` format
        if let legacy = try? JSONDecoder().decode([String: FrecencyRecord].self, from: data) {
            records = legacy
            latches = []
        } else if !AtomicJSONStore.quarantine(fileURL) {
            // 退避できなければ原本を上書きしない。
            readBlocked = true
            persistenceFailed = true
        }
    }
}
