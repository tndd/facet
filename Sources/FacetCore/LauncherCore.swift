import Foundation

// MARK: - Launcher Query Parsing

public enum LauncherSearchMode: Equatable, Sendable {
    case all
    case files
    case clipboard
    case note
    case terminal
}

public struct ParsedLauncherQuery: Equatable, Sendable {
    public let mode: LauncherSearchMode
    public let term: String
    public let explicitPrefix: Bool

    public init(mode: LauncherSearchMode, term: String, explicitPrefix: Bool) {
        self.mode = mode
        self.term = term
        self.explicitPrefix = explicitPrefix
    }

    /// Parses raw search input while respecting an explicit tab override.
    /// - Leading space `" "`, `"'"`, or `"f "` enters File Search mode (Alfred-style).
    /// - Leading `"cb "` or `"clip "` enters Clipboard History mode.
    /// - Leading `"<prefix> "` (default `"k "`, `"n "`, `"m "`, user-configurable) enters Quick Note mode.
    /// - Leading `"t "` enters Disposable Quick Terminal mode.
    public static func parse(
        _ raw: String,
        forcedMode: LauncherSearchMode? = nil,
        notePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes
    ) -> ParsedLauncherQuery {
        if let forcedMode, forcedMode != .all {
            let trimmed = forcedMode == .terminal || forcedMode == .note
                ? raw
                : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedLauncherQuery(mode: forcedMode, term: trimmed, explicitPrefix: false)
        }

        if raw.hasPrefix(" ") {
            let rest = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        if raw.hasPrefix("'") {
            let rest = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("f ") {
            let rest = String(raw.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        if lower == "cb" || lower.hasPrefix("cb ") {
            let rest = lower == "cb" ? "" : String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .clipboard, term: rest, explicitPrefix: true)
        }
        if lower == "clip" || lower.hasPrefix("clip ") {
            let rest = lower == "clip" ? "" : String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .clipboard, term: rest, explicitPrefix: true)
        }
        if lower.hasPrefix("t ") {
            let rest = String(raw.dropFirst(2))
            return ParsedLauncherQuery(mode: .terminal, term: rest, explicitPrefix: true)
        }
        for prefix in notePrefixes {
            let token = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !token.isEmpty else { continue }
            let tokenLen = token.count
            if raw.count > tokenLen,
               raw.prefix(tokenLen).lowercased() == token {
                let afterPrefix = raw.dropFirst(tokenLen)
                if afterPrefix.first == " " {
                    let rest = String(afterPrefix.dropFirst())
                    return ParsedLauncherQuery(mode: .note, term: rest, explicitPrefix: true)
                }
            }
        }

        return ParsedLauncherQuery(
            mode: .all,
            term: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            explicitPrefix: false
        )
    }
}

// MARK: - Fast Fuzzy Matcher (ASCII fast-path + Unicode fallback)

public enum FuzzyMatcher {
    /// Scores how well `query` matches `target`. Returns `nil` if no match.
    /// Higher score = stronger match (exact > prefix > word-boundary/acronym > substring > subsequence).
    public static func score(query rawQuery: String, target rawTarget: String) -> Int? {
        let qStr = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !qStr.isEmpty else { return 0 }
        guard !rawTarget.isEmpty else { return nil }

        let qLower = qStr.lowercased()
        let tLower = rawTarget.lowercased()

        if qLower == tLower {
            return 2000 - tLower.count
        }
        if tLower.hasPrefix(qLower) {
            return 1400 + qLower.count * 12 - tLower.count
        }

        // Fast UTF-8 byte path when both strings are pure ASCII (covers >90% of app queries in ~3 µs)
        if qLower.utf8.allSatisfy({ $0 < 128 }) && tLower.utf8.allSatisfy({ $0 < 128 }) {
            return scoreASCII(query: Array(qLower.utf8), target: Array(tLower.utf8))
        }

        return scoreUnicode(query: Array(qLower), target: Array(tLower))
    }

    /// Best score across multiple candidate aliases (e.g., English name, localized Japanese name, keywords).
    public static func bestScore(query: String, candidates: [String]) -> Int? {
        var best: Int?
        for (idx, candidate) in candidates.enumerated() where !candidate.isEmpty {
            if let s = score(query: query, target: candidate) {
                // Slight preference for primary display name over secondary alias
                let weighted = idx == 0 ? s + 8 : s
                if let current = best {
                    if weighted > current { best = weighted }
                } else {
                    best = weighted
                }
            }
        }
        return best
    }

    private static func isSeparator(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 45 || byte == 95 || byte == 46 || byte == 47 // space, -, _, ., /
    }

    private static func scoreASCII(query: [UInt8], target: [UInt8]) -> Int? {
        let qLen = query.count
        let tLen = target.count
        guard qLen <= tLen else { return nil }

        // Check contiguous substring match first for strong word-boundary or inner-substring bonus
        var substringScore: Int?
        if let idx = findSubslice(query, in: target) {
            let atBoundary = (idx == 0) || isSeparator(target[idx - 1])
            substringScore = (atBoundary ? 1100 : 750) + qLen * 10 - idx * 2 - tLen
        }

        // Subsequence match with word-boundary & consecutive-run rewards (e.g. "am" -> "Activity Monitor")
        var qi = 0
        var score = 0
        var consecutive = 0
        var boundaryHits = 0
        var firstMatchIndex = -1

        for ti in 0..<tLen {
            let b = target[ti]
            if b == query[qi] {
                if firstMatchIndex < 0 { firstMatchIndex = ti }
                let isBoundary = (ti == 0) || isSeparator(target[ti - 1])
                if isBoundary {
                    score += 36
                    boundaryHits += 1
                } else {
                    score += 10
                }
                score += consecutive * 14
                consecutive += 1
                qi += 1
                if qi == qLen {
                    if boundaryHits == qLen {
                        score += 220 // Full acronym match (e.g., "vsc" -> "Visual Studio Code")
                    }
                    let subseqScore = 300 + score - firstMatchIndex * 2 - (tLen - qLen)
                    if let sub = substringScore {
                        return max(sub, subseqScore)
                    }
                    return subseqScore
                }
            } else {
                consecutive = 0
            }
        }
        return substringScore
    }

    private static func findSubslice(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        let nLen = needle.count
        let hLen = haystack.count
        guard nLen > 0, nLen <= hLen else { return nil }
        let first = needle[0]
        var i = 0
        let limit = hLen - nLen
        while i <= limit {
            if haystack[i] == first {
                var j = 1
                while j < nLen && haystack[i + j] == needle[j] { j += 1 }
                if j == nLen { return i }
            }
            i += 1
        }
        return nil
    }

    private static func scoreUnicode(query: [Character], target: [Character]) -> Int? {
        let qLen = query.count
        let tLen = target.count
        guard qLen <= tLen else { return nil }

        // Contiguous substring check
        var substringScore: Int?
        let limit = tLen - qLen
        for i in 0...limit {
            var matched = true
            for j in 0..<qLen where target[i + j] != query[j] {
                matched = false
                break
            }
            if matched {
                let atBoundary = (i == 0) || target[i - 1].isWhitespace || target[i - 1] == "-" || target[i - 1] == "_"
                substringScore = (atBoundary ? 1100 : 800) + qLen * 12 - i * 2 - tLen
                break
            }
        }

        // Subsequence check
        var qi = 0
        var score = 0
        var consecutive = 0
        for ti in 0..<tLen {
            if target[ti] == query[qi] {
                let atBoundary = (ti == 0) || target[ti - 1].isWhitespace
                score += (atBoundary ? 32 : 10) + consecutive * 12
                consecutive += 1
                qi += 1
                if qi == qLen {
                    let subseqScore = 300 + score - (tLen - qLen)
                    return max(substringScore ?? Int.min, subseqScore)
                }
            } else {
                consecutive = 0
            }
        }
        return substringScore
    }
}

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
        } else {
            readBlocked = true
            persistenceFailed = true
        }
    }
}

// MARK: - Clipboard History Store (Pure Core, Memory-Bounded, Deduplicating)

public struct ClipboardEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let copiedAt: Date
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let singleLinePreview: String
    public let lineCount: Int
    public let characterCount: Int

    enum CodingKeys: String, CodingKey {
        case id, text, copiedAt, sourceAppName, sourceBundleID
    }

    public init(
        id: UUID = UUID(),
        text: String,
        copiedAt: Date = Date(),
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil
    ) {
        self.id = id
        self.text = text
        self.copiedAt = copiedAt
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        let stats = Self.computeMetadata(for: text)
        self.singleLinePreview = stats.preview
        self.lineCount = stats.lines
        self.characterCount = stats.chars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let text = try c.decode(String.self, forKey: .text)
        let copiedAt = try c.decode(Date.self, forKey: .copiedAt)
        let sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        let sourceBundleID = try c.decodeIfPresent(String.self, forKey: .sourceBundleID)
        self.init(id: id, text: text, copiedAt: copiedAt, sourceAppName: sourceAppName, sourceBundleID: sourceBundleID)
    }

    public static func == (lhs: ClipboardEntry, rhs: ClipboardEntry) -> Bool {
        lhs.id == rhs.id
            && lhs.text == rhs.text
            && lhs.copiedAt == rhs.copiedAt
            && lhs.sourceAppName == rhs.sourceAppName
            && lhs.sourceBundleID == rhs.sourceBundleID
    }

    private static func computeMetadata(for text: String) -> (preview: String, lines: Int, chars: Int) {
        // Single-pass scan for preview (capped at 140 chars), lineCount, and characterCount
        // instead of 3x full-string replacingOccurrences on up to 256 KB on every SwiftUI row render.
        var preview = ""
        preview.reserveCapacity(144)
        var previewCount = 0
        var truncated = false
        var started = false
        var lines = 1
        var chars = 0

        for ch in text {
            chars += 1
            if ch == "\n" || ch == "\r\n" {
                lines += 1
            }
            if !truncated {
                let isBreakOrTab = (ch == "\n" || ch == "\r" || ch == "\r\n" || ch == "\t")
                if !started {
                    if isBreakOrTab || ch.isWhitespace { continue }
                    started = true
                }
                if previewCount < 140 {
                    preview.append(isBreakOrTab ? " " : ch)
                    previewCount += 1
                } else if !isBreakOrTab && !ch.isWhitespace {
                    truncated = true
                }
            }
        }
        while let last = preview.last, last.isWhitespace {
            preview.removeLast()
        }
        if truncated {
            preview.append("…")
        }
        return (preview, lines, chars)
    }
}

public final class ClipboardHistoryStore {
    public static let maxStoredBytes = 256 * 1024

    public private(set) var entries: [ClipboardEntry] = []
    public var maxItems: Int {
        didSet {
            maxItems = max(10, min(200, maxItems))
            trimIfNeeded()
        }
    }

    private let fileURL: URL?
    private let ioQueue = DispatchQueue(label: "facet.launcher.clipboard.io", qos: .utility)
    private let stateLock = NSLock()
    private var dirty = false
    public private(set) var persistenceFailed = false
    private var readBlocked = false

    public init(maxItems: Int = 50, url: URL? = nil) {
        self.maxItems = max(10, min(200, maxItems))
        self.fileURL = url
        load()
    }

    /// Records copied text. Skips whitespace-only strings and oversized blobs (>256 KB).
    /// Deduplicates by moving an existing identical entry to the top.
    @discardableResult
    public func record(
        text: String,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        now: Date = Date()
    ) -> Bool {
        guard text.utf8.count <= Self.maxStoredBytes else { return false }
        guard text.contains(where: { !$0.isWhitespace }) else { return false }

        if let first = entries.first, first.text == text {
            return false
        }
        if let existingIdx = entries.firstIndex(where: { $0.text == text }) {
            entries.remove(at: existingIdx)
        }
        entries.insert(
            ClipboardEntry(text: text, copiedAt: now, sourceAppName: sourceAppName, sourceBundleID: sourceBundleID),
            at: 0
        )
        trimIfNeeded()
        setDirty(true)
        return true
    }

    public func search(query: String) -> [ClipboardEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return entries }
        return entries.filter { entry in
            entry.text.range(of: q, options: .caseInsensitive) != nil
                || (entry.sourceAppName?.range(of: q, options: .caseInsensitive) != nil)
        }
    }

    public func remove(id: UUID) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries.remove(at: idx)
            setDirty(true)
        }
    }

    public func clear() {
        let hadBlocked = readBlocked
        guard !entries.isEmpty || hadBlocked else { return }
        entries.removeAll()
        readBlocked = false
        setDirty(true)
        flush()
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

    /// Asynchronous off-main-thread flush for periodic/debounced saves so up to 50 MB JSON never stalls UI.
    public func flushAsync() {
        guard isDirty(), let fileURL, !readBlocked else { return }
        let snapshot = entries
        setDirty(false)
        ioQueue.async { [weak self] in
            do {
                try AtomicJSONStore.write(snapshot, to: fileURL)
                self?.stateLock.lock()
                self?.persistenceFailed = false
                self?.stateLock.unlock()
            } catch {
                self?.stateLock.lock()
                self?.dirty = true
                self?.persistenceFailed = true
                self?.stateLock.unlock()
                NSLog("履歴の保存失敗 (%ld)", (error as NSError).code)
            }
        }
    }

    public func flush() {
        // Wait for any in-flight async flush so failed writes restore `dirty = true` before checking.
        ioQueue.sync {}
        guard isDirty(), let fileURL, !readBlocked else { return }
        let snapshot = entries
        var failed = false
        ioQueue.sync {
            do {
                try AtomicJSONStore.write(snapshot, to: fileURL)
            } catch {
                failed = true
                NSLog("履歴の保存失敗 (%ld)", (error as NSError).code)
            }
        }
        stateLock.lock()
        if !failed {
            dirty = false
        }
        persistenceFailed = failed
        stateLock.unlock()
    }

    private func trimIfNeeded() {
        if entries.count > maxItems {
            entries.removeLast(entries.count - maxItems)
        }
    }

    private func load() {
        guard let fileURL else { return }
        do {
            guard let data = try AtomicJSONStore.read(fileURL) else { return }
            let decoded = try JSONDecoder().decode([ClipboardEntry].self, from: data)
            entries = Array(decoded.prefix(maxItems))
        } catch {
            readBlocked = true
            persistenceFailed = true
        }
    }
}

public enum AtomicJSONStore {
    public static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    public static func write<T: Encodable>(_ value: T, to fileURL: URL, encoder: JSONEncoder = JSONEncoder()) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: fileURL, options: .atomic)
    }
}

public enum LauncherPathUtilities {
    /// 索引更新前の削除・移動に対応するため、上位から表示枠が埋まるまで実在する候補を選ぶ。
    public static func visibleResults<S: Sequence>(
        _ ranked: S, limit: Int, path: (S.Element) -> String?
    ) -> [S.Element] {
        guard limit > 0 else { return [] }
        var result: [S.Element] = []
        for item in ranked {
            if let path = path(item), !isAvailable(path) { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }
    public static func isAvailable(_ path: String) -> Bool {
        !SpotlightQueryHelper.isExcludedSpotlightPath(path) && FileManager.default.fileExists(atPath: path)
    }

    public static func abbreviatePath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        if path == homeDirectory { return "~" }
        if path.hasPrefix(homeDirectory + "/") {
            return "~" + path.dropFirst(homeDirectory.count)
        }
        return path
    }
}

public enum SpotlightQueryHelper {
    public static func escapeQueryLiteral(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\\", "'", "\"", "*", "?":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    /// Splits a raw file search query into normalized lowercase tokens (e.g. `"dev arch"` -> `["dev", "arch"]`).
    public static func parseFileSearchTokens(_ rawTerm: String) -> [String] {
        rawTerm
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func nameMatchScore(lowerName: String, token: String) -> Int? {
        if lowerName == token {
            return 1000
        }
        if let dotIdx = lowerName.lastIndex(of: "."),
           dotIdx != lowerName.startIndex,
           lowerName[..<dotIdx] == token {
            return 850
        }
        if lowerName.hasPrefix(token) {
            return 500
        }
        if let range = lowerName.range(of: token) {
            let atBoundary: Bool
            if range.lowerBound == lowerName.startIndex {
                atBoundary = true
            } else {
                let prev = lowerName[lowerName.index(before: range.lowerBound)]
                atBoundary = prev == " " || prev == "-" || prev == "_" || prev == "."
            }
            return atBoundary ? 320 : 200
        }
        return nil
    }

    /// Matches multi-token queries (e.g. `"dev arch"` -> `**/dev/**/arch`, or `"mac pass"` -> `"Mac Passthrough.app"`).
    /// Supports both ordered parent-directory hierarchy matching and multi-word filename matching.
    public static func matchMultiTokenPathOrName(name: String, path: String, tokens: [String]) -> Int? {
        guard tokens.count >= 2 else {
            guard let single = tokens.first else { return 0 }
            return nameMatchScore(lowerName: name.lowercased(), token: single)
        }

        let lowerName = name.lowercased()
        var bestScore: Int?

        // Pattern A: Ordered path hierarchy match (`**/t1/**/t2/.../**/leaf`)
        let parentTokens = Array(tokens.dropLast())
        let leafToken = tokens.last!
        if let leafScore = nameMatchScore(lowerName: lowerName, token: leafToken) {
            let allSegments = path.split(separator: "/").map { $0.lowercased() }
            if allSegments.count > 1 {
                let parentSegments = Array(allSegments.dropLast())
                if let parentScore = matchOrderedParentSegments(parentSegments, tokens: parentTokens) {
                    bestScore = leafScore + parentScore
                }
            }
        }

        // Pattern B: Multi-word filename match (all tokens present in `name`, e.g. `"mac pass"` -> `"Mac Passthrough.app"`)
        var allInName = true
        var multiWordScore = 450
        for tok in tokens {
            if let s = nameMatchScore(lowerName: lowerName, token: tok) {
                multiWordScore += min(s, 300)
            } else {
                allInName = false
                break
            }
        }
        if allInName {
            bestScore = max(bestScore ?? Int.min, multiWordScore)
        }

        return bestScore
    }

    /// Matches `tokens` in order against `segments`, preferring exact matches and segments closest to the target file.
    private static func matchOrderedParentSegments(_ segments: [String], tokens: [String]) -> Int? {
        // Match from right to left (closest parent first) so `dev arch` prefers the nearest `dev` parent.
        var segIdx = segments.count - 1
        var totalBonus = 0
        for tok in tokens.reversed() {
            var matched = false
            while segIdx >= 0 {
                let seg = segments[segIdx]
                let matchKindScore: Int?
                if seg == tok {
                    matchKindScore = 260
                } else if seg.hasPrefix(tok) {
                    matchKindScore = 180
                } else if seg.contains(tok) {
                    matchKindScore = 100
                } else {
                    matchKindScore = nil
                }

                if let kindScore = matchKindScore {
                    let distanceFromLeaf = (segments.count - 1) - segIdx
                    let proximityBonus = distanceFromLeaf == 0 ? 120 : (distanceFromLeaf == 1 ? 60 : 0)
                    totalBonus += kindScore + proximityBonus
                    segIdx -= 1
                    matched = true
                    break
                }
                segIdx -= 1
            }
            if !matched { return nil }
        }
        return totalBonus
    }

    /// Paths that should never appear in Spotlight results (files inside `.app` bundles and Trash).
    public static func isExcludedSpotlightPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains(".app/") || lower.contains("/.trash/") || lower.contains("/.trashes/")
    }

    /// Returns a negative ranking penalty for noisy build/cache/archive paths instead of hiding them completely.
    /// `dist/` paths are intentionally never penalized so built distribution bundles stay prominent.
    public static func noisePenalty(forPath path: String) -> Int {
        if path.contains("/.git/")
            || path.contains("/node_modules/")
            || path.contains("/.build/")
            || path.contains("/DerivedData/")
            || path.contains("/__pycache__/")
            || path.contains("/.venv/")
            || path.contains("/venv/")
            || path.contains("/site-packages/")
            || path.contains("/.gradle/")
            || path.contains("/.swiftpm/")
            || path.contains("/Pods/")
            || path.contains("/build/intermediates/")
            || path.contains("/build/tmp/")
            || path.contains("/build/generated/")
            || path.contains("/build/reports/")
            || path.contains("/build/test-results/")
            || path.contains("/build/outputs/")
        {
            return -700
        }

        let lowerPath = path.lowercased()
        let noisyExtensions = [".class", ".dex", ".o", ".d", ".swiftmodule", ".swiftdoc", ".pyc", ".map"]
        for ext in noisyExtensions where lowerPath.hasSuffix(ext) {
            return -700
        }

        if !path.contains("/dist/") && (path.contains("/build/") || path.contains("/target/")) {
            return -300
        }

        if path.contains("/_archived/") {
            return -80
        }

        return 0
    }

    public static func isNoisyPath(_ path: String) -> Bool {
        noisePenalty(forPath: path) <= -700
    }

    /// Ranking penalty for `.app` bundles discovered via Spotlight outside standard Applications folders.
    /// Keeps `dist/*.app` unpenalized while demoting intermediate build/archive bundles.
    public static func appPathPenalty(forPath path: String) -> Int {
        if path.contains("/.build/")
            || path.contains("/DerivedData/")
            || path.contains("/node_modules/")
            || path.contains("/build/intermediates/")
            || path.contains("/build/tmp/")
        {
            return -600
        }
        if !path.contains("/dist/") && (path.contains("/build/") || path.contains("/target/")) {
            return -220
        }
        if path.contains("/_archived/") {
            return -120
        }
        return 0
    }

    public static func recencyBonus(lastUsedDate: Date?, now: Date = Date()) -> Int {
        guard let lastUsedDate else { return 0 }
        let ageHours = max(0, now.timeIntervalSince(lastUsedDate) / 3600.0)
        if ageHours < 2.0 { return 220 }
        if ageHours < 24.0 { return 160 }
        if ageHours < 24.0 * 7.0 { return 110 }
        if ageHours < 24.0 * 30.0 { return 60 }
        if ageHours < 24.0 * 90.0 { return 25 }
        return 0
    }

    public static func rankFileHit(
        name: String,
        path: String,
        isDirectory: Bool,
        lowerTerm: String,
        lastUsedDate: Date? = nil,
        frecencyBonus: Int = 0,
        now: Date = Date()
    ) -> Int {
        let baseScore = nameMatchScore(lowerName: name.lowercased(), token: lowerTerm) ?? 0
        return finalizeFileRank(
            baseScore: baseScore,
            path: path,
            isDirectory: isDirectory,
            lastUsedDate: lastUsedDate,
            frecencyBonus: frecencyBonus,
            now: now
        )
    }

    /// Ranks a file hit against single- or multi-token queries (`"arch"`, `"dev arch"`, `"mac pass"`).
    /// Returns `nil` when the hit does not satisfy the query tokens.
    public static func rankFileHitIfMatching(
        name: String,
        path: String,
        isDirectory: Bool,
        tokens: [String],
        lastUsedDate: Date? = nil,
        frecencyBonus: Int = 0,
        now: Date = Date()
    ) -> Int? {
        guard !tokens.isEmpty else { return nil }
        let baseScore: Int
        if tokens.count == 1 {
            guard let s = nameMatchScore(lowerName: name.lowercased(), token: tokens[0]) else {
                return nil
            }
            baseScore = s
        } else {
            guard let s = matchMultiTokenPathOrName(name: name, path: path, tokens: tokens) else {
                return nil
            }
            baseScore = s
        }
        return finalizeFileRank(
            baseScore: baseScore,
            path: path,
            isDirectory: isDirectory,
            lastUsedDate: lastUsedDate,
            frecencyBonus: frecencyBonus,
            now: now
        )
    }

    private static func finalizeFileRank(
        baseScore: Int,
        path: String,
        isDirectory: Bool,
        lastUsedDate: Date?,
        frecencyBonus: Int,
        now: Date
    ) -> Int {
        var rank = baseScore
        if isDirectory { rank += 60 }
        let depth = path.split(separator: "/").count
        rank -= depth * 12
        rank += recencyBonus(lastUsedDate: lastUsedDate, now: now)
        rank += frecencyBonus
        rank += noisePenalty(forPath: path)
        return rank
    }
}
