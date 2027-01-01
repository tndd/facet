import Foundation
import FacetCore

struct SpotlightFileHit: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let parentDisplayPath: String
    var isDirectory: Bool
    let isApplication: Bool
    let lastUsedDate: Date?
    var origin = "Spotlight"
}

/// Low-latency, zero-background-cost Spotlight search using CoreServices MDQuery.
/// - Zero idle cost when launcher is closed (no timers, no background indexing).
/// - Uses prefetched `MDQueryGetAttributeValueOfResultAtIndex` for contentType / displayName / lastUsedDate
///   (avoiding per-item XPC round-trips; ~6ms vs ~330ms for 500 items).
/// - Files mode uses a 2-lane parallel query with streaming delivery:
///   - Lane A (priority): exact name matches & word-prefix folders (`maxRawCount: 150`) — streams to UI
///     immediately as soon as it finishes (~25ms), never blocked by the broader lane.
///   - Lane B (broad): word-prefix (`cdw`) matches (`maxRawCount: 250–500`), merging into the results once done
///     and falling back to `*leaf*` only when fewer than 4 clean (non-noisy) hits are found.
/// - Supports multi-token path-hierarchy queries (e.g. `dev arch` -> `**/dev/**/arch`) as well as multi-word
///   filenames (e.g. `mac pass` -> `Mac Passthrough.app`).
/// - All mode also gets an on-demand Spotlight `.app` lane + session cache (Alfred-style) so custom bundles like
///   `~/repo/dev/*/dist/*.app` appear automatically alongside the 0ms in-memory `AppIndexService`.
final class SpotlightFileSearch {
    private struct CacheEntry {
        let timestamp: TimeInterval
        let hits: [SpotlightFileHit]
    }

    /// アプリ検索。検索の実行部分だけを共有し、取り消しと記憶は別に持つ。
    let apps: SpotlightAppSearch
    private let runner: SpotlightQueryRunner
    private let lock = NSLock()

    // Files mode state
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var recentCache: [String: CacheEntry] = [:]

    private static let cacheTTL: TimeInterval = 30.0
    private static let maxCacheEntries = 24
    private static let priorityLaneMaxRawCount = 150
    private static let broadLaneShortQueryMaxRawCount = 250
    private static let broadLaneMaxRawCount = 500
    private static let fallbackLaneMaxRawCount = 300

    init() {
        let runner = SpotlightQueryRunner()
        self.runner = runner
        apps = SpotlightAppSearch(runner: runner)
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        lock.unlock()
    }

    func invalidate(path: String) {
        apps.invalidate(path: path)
        lock.lock()
        defer { lock.unlock() }
        recentCache.removeAll()
    }

    func cancelAll() {
        cancel()
        apps.cancel()
    }

    /// Returns cached hits synchronously if this exact normalized query was searched within the last 30 seconds.
    func cachedResults(for rawTerm: String) -> [SpotlightFileHit]? {
        let tokens = SpotlightQueryHelper.parseFileSearchTokens(rawTerm)
        guard !tokens.isEmpty, rawTerm.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return nil }
        let key = tokens.joined(separator: " ")
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if let entry = recentCache[key], now - entry.timestamp <= Self.cacheTTL {
            return entry.hits
        }
        return nil
    }

    /// Searches home-scoped Spotlight files using the 2-lane streaming strategy (priority exact/folder + broad word-prefix).
    /// Returns up to `candidatePoolSize` pre-ranked hits so the caller can apply live frecency/query-latch ranking.
    func search(
        term rawTerm: String,
        limit: Int = 40,
        debounceMs: Int = 65,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = SpotlightQueryHelper.parseFileSearchTokens(trimmed)
        cancel()
        guard trimmed.count >= 2, !tokens.isEmpty else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        let poolLimit = max(limit, 40)
        if let cached = cachedResults(for: trimmed) {
            DispatchQueue.main.async { completion(Array(cached.prefix(poolLimit))) }
            return
        }

        lock.lock()
        let myGen = generation
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.executeFileSearch(tokens: tokens, limit: poolLimit, expectedGeneration: myGen, completion: completion)
        }

        lock.lock()
        pendingWork = work
        lock.unlock()

        if debounceMs <= 0 {
            runner.queue.async(execute: work)
        } else {
            runner.queue.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
        }
    }

    // MARK: - Files Mode 2-Lane Streaming Execution

    private func executeFileSearch(
        tokens: [String],
        limit: Int,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        guard let leafToken = tokens.last else { return }
        let escapedLeaf = SpotlightQueryHelper.escapeQueryLiteral(leafToken)
        let cacheKey = tokens.joined(separator: " ")
        let now = Date()

        // Lane A (Priority): exact leaf matches + word-prefix folders (~25ms).
        // Streams directly to the UI as soon as it finishes without waiting for the broader lane.
        let priorityPredicate = "((kMDItemFSName == '\(escapedLeaf)'cd || kMDItemDisplayName == '\(escapedLeaf)'cd) || ((kMDItemFSName == '\(escapedLeaf)*'cdw || kMDItemDisplayName == '\(escapedLeaf)*'cdw) && kMDItemContentType == 'public.folder'))"

        // Lane B (Broad): word-boundary prefix match (`cdw`) on the leaf token.
        let broadPredicate = "(kMDItemFSName == '\(escapedLeaf)*'cdw || kMDItemDisplayName == '\(escapedLeaf)*'cdw)"
        let broadMaxCount = (tokens.count == 1 && leafToken.count <= 2)
            ? Self.broadLaneShortQueryMaxRawCount
            : Self.broadLaneMaxRawCount

        let group = DispatchGroup()
        let stateLock = NSLock()
        var priorityHits: [SpotlightFileHit] = []
        var broadHits: [SpotlightFileHit] = []
        var streamedPaths: [String] = []
        var broadFinished = false
        var hasFailedLane = false

        group.enter()
        runner.queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            let hits = self.runFileMDQuery(
                predicate: priorityPredicate,
                maxRawCount: Self.priorityLaneMaxRawCount,
                expectedGeneration: expectedGeneration
            )
            guard self.isCurrent(expectedGeneration) else { return }

            let ranked = self.mergeAndRankFileHits([hits ?? []], tokens: tokens, now: now, limit: limit)
            stateLock.lock()
            priorityHits = hits ?? []
            if hits == nil { hasFailedLane = true }
            let shouldStreamNow = !broadFinished && !ranked.isEmpty
            if shouldStreamNow {
                streamedPaths = ranked.map(\.path)
            }
            stateLock.unlock()

            if shouldStreamNow {
                DispatchQueue.main.async { completion(ranked) }
            }
        }

        group.enter()
        runner.queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            let hits = self.runFileMDQuery(
                predicate: broadPredicate,
                maxRawCount: broadMaxCount,
                expectedGeneration: expectedGeneration
            )
            stateLock.lock()
            broadHits = hits ?? []
            if hits == nil { hasFailedLane = true }
            broadFinished = true
            stateLock.unlock()
        }

        // Use group.notify instead of blocking a worker thread in group.wait()!
        group.notify(queue: runner.queue) { [weak self] in
            guard let self, self.isCurrent(expectedGeneration) else { return }

            stateLock.lock()
            let pHits = priorityHits
            let bHits = broadHits
            let alreadyStreamed = streamedPaths
            let isPartial = hasFailedLane
            stateLock.unlock()

            let primaryRanked = self.mergeAndRankFileHits(
                [pHits, bHits],
                tokens: tokens,
                now: now,
                limit: limit
            )
            let cleanPrimaryCount = primaryRanked.reduce(0) {
                $0 + (SpotlightQueryHelper.noisePenalty(forPath: $1.path) == 0 ? 1 : 0)
            }

            if !primaryRanked.isEmpty {
                if cleanPrimaryCount >= 4 && !isPartial {
                    self.storeCache(key: cacheKey, hits: primaryRanked)
                }
                if primaryRanked.map(\.path) != alreadyStreamed {
                    DispatchQueue.main.async { completion(primaryRanked) }
                }
            } else if alreadyStreamed.isEmpty && leafToken.count < 2 {
                DispatchQueue.main.async { completion([]) }
                return
            }

            // Run slower mid-word `*leaf*` fallback only when fewer than 4 clean hits were found and leaf >= 2 chars.
            guard cleanPrimaryCount < 4, leafToken.count >= 2 else { return }

            let fallbackPredicate = "(kMDItemFSName == '*\(escapedLeaf)*'cd || kMDItemDisplayName == '*\(escapedLeaf)*'cd)"
            let fallbackHits = self.runFileMDQuery(
                predicate: fallbackPredicate,
                maxRawCount: Self.fallbackLaneMaxRawCount,
                expectedGeneration: expectedGeneration
            )

            guard self.isCurrent(expectedGeneration) else { return }

            let finalRanked = self.mergeAndRankFileHits(
                [primaryRanked, fallbackHits ?? []],
                tokens: tokens,
                now: now,
                limit: limit
            )
            // 実行できなかった検索を「見つからない」として覚えると、直後にやり直しても結果が出ない。
            if !isPartial && fallbackHits != nil {
                self.storeCache(key: cacheKey, hits: finalRanked)
            }
            if finalRanked.map(\.path) != primaryRanked.map(\.path) || primaryRanked.isEmpty {
                DispatchQueue.main.async { completion(finalRanked) }
            }
        }
    }

    private func mergeAndRankFileHits(
        _ batches: [[SpotlightFileHit]],
        tokens: [String],
        now: Date,
        limit: Int
    ) -> [SpotlightFileHit] {
        var seen = Set<String>()
        var scored: [(hit: SpotlightFileHit, rank: Int)] = []
        scored.reserveCapacity(batches.reduce(0) { $0 + $1.count })

        for batch in batches {
            for hit in batch where seen.insert(hit.path).inserted {
                guard let rank = SpotlightQueryHelper.rankFileHitIfMatching(
                    name: hit.name,
                    path: hit.path,
                    isDirectory: hit.isDirectory,
                    tokens: tokens,
                    lastUsedDate: hit.lastUsedDate,
                    frecencyBonus: 0,
                    now: now
                ) else {
                    continue
                }
                scored.append((hit, rank))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.hit.name.localizedCaseInsensitiveCompare(rhs.hit.name) == .orderedAscending
        }

        return Array(scored.prefix(limit).map(\.hit))
    }

    /// - Returns: 途中で不要になったか、検索を実行できなかったときは nil。
    private func runFileMDQuery(predicate: String, maxRawCount: Int, expectedGeneration: UInt64) -> [SpotlightFileHit]? {
        runner.run(
            predicate: predicate,
            maxCount: maxRawCount,
            isCurrent: { self.isCurrent(expectedGeneration) },
            transform: Self.hit
        )
    }

    private static func hit(_ row: SpotlightQueryRunner.Row) -> SpotlightFileHit? {
        guard let path = row.path, !SpotlightQueryHelper.isExcludedSpotlightPath(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        let contentType = row.contentType ?? ""
        return SpotlightFileHit(
            id: "file:\(path)",
            name: url.lastPathComponent,
            path: path,
            parentDisplayPath: LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path),
            isDirectory: contentType == "public.folder",
            isApplication: contentType == "com.apple.application-bundle" || url.pathExtension.lowercased() == "app",
            lastUsedDate: row.lastUsedDate
        )
    }

    // MARK: - Helpers

    private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGeneration
    }

    private func storeCache(key: String, hits: [SpotlightFileHit]) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if recentCache.count >= Self.maxCacheEntries {
            if let oldestKey = recentCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                recentCache.removeValue(forKey: oldestKey)
            }
        }
        recentCache[key] = CacheEntry(timestamp: now, hits: hits)
        lock.unlock()
    }
}
