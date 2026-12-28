import CoreServices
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

    private struct AppQueryCacheEntry {
        let timestamp: TimeInterval
    }

    private let queue = DispatchQueue(label: "facet.launcher.spotlight", qos: .userInteractive, attributes: .concurrent)
    private let lock = NSLock()

    // Files mode state
    private var activeQueries: [UInt64: [MDQuery]] = [:]
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var cachedScopes: [String]?
    private var recentCache: [String: CacheEntry] = [:]

    // All mode Spotlight `.app` discovery state (Alfred-style session cache)
    private var activeAppQueries: [UInt64: MDQuery] = [:]
    private var appPendingWork: DispatchWorkItem?
    private var appGeneration: UInt64 = 0
    private var discoveredAppsByPath: [String: IndexedApp] = [:]
    private var recentAppQueryCache: [String: AppQueryCacheEntry] = [:]

    private static let cacheTTL: TimeInterval = 30.0
    private static let maxCacheEntries = 24
    private static let maxDiscoveredApps = 128
    private static let priorityLaneMaxRawCount = 150
    private static let broadLaneShortQueryMaxRawCount = 250
    private static let broadLaneMaxRawCount = 500
    private static let fallbackLaneMaxRawCount = 300
    private static let appLaneMaxRawCount = 80

    /// Note: `kMDItemPath` is NOT populated in `MDQueryGetAttributeValueOfResultAtIndex`, so we only request
    /// attributes that Spotlight actually prefetches into the query value list (avoiding per-item XPC IPC).
    private static let prefetchAttributes: CFArray = [
        kMDItemFSName!,
        kMDItemDisplayName!,
        kMDItemContentType!,
        kMDItemLastUsedDate!
    ] as CFArray
    private static let sortAttributes: CFArray = [kMDItemLastUsedDate!] as CFArray

    init() {
        // Pre-resolve home directory scopes once off the main thread so the first query has zero FS scan overhead.
        queue.async { [weak self] in
            _ = self?.resolveSearchScopes()
        }
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        let running = activeQueries.values.flatMap { $0 }
        activeQueries.removeAll()
        lock.unlock()
        for q in running {
            MDQueryStop(q)
        }
    }

    func cancelAppSearch() {
        lock.lock()
        appGeneration &+= 1
        appPendingWork?.cancel()
        appPendingWork = nil
        let running = Array(activeAppQueries.values)
        activeAppQueries.removeAll()
        lock.unlock()
        for q in running {
            MDQueryStop(q)
        }
    }

    func invalidate(path: String) {
        lock.lock()
        defer { lock.unlock() }
        discoveredAppsByPath.removeValue(forKey: path)
        recentCache.removeAll()
        recentAppQueryCache.removeAll()
    }

    func cancelAll() {
        cancel()
        cancelAppSearch()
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

    /// Returns custom `.app` bundles previously discovered via Spotlight during this session (0ms in-memory).
    func cachedDiscoveredApps() -> [IndexedApp] {
        lock.lock()
        defer { lock.unlock() }
        return Array(discoveredAppsByPath.values)
    }

    /// Searches home-scoped Spotlight files using the 2-lane streaming strategy (priority exact/folder + broad word-prefix).
    /// Returns up to `candidatePoolSize` pre-ranked hits so the caller can apply live frecency/query-latch ranking.
    func search(
        term rawTerm: String,
        limit: Int = 40,
        debounceMs: Int = 8,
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
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
        }
    }

    /// On-demand Spotlight `.app` search for All mode (e.g. finds `~/repo/dev/arch/dist/Arch.app`).
    /// Calls `completion(true)` on the main thread if new apps were added to the session cache.
    func searchApplications(
        term rawTerm: String,
        debounceMs: Int = 20,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelAppSearch()
        guard term.count >= 2 else { return }

        let key = term.lowercased()
        let nowUptime = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let entry = recentAppQueryCache[key], nowUptime - entry.timestamp <= Self.cacheTTL {
            lock.unlock()
            return
        }
        let myGen = appGeneration
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.executeAppSearch(term: term, cacheKey: key, expectedGeneration: myGen, completion: completion)
        }

        lock.lock()
        appPendingWork = work
        lock.unlock()

        if debounceMs <= 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
        }
    }

    private func resolveSearchScopes() -> [String] {
        lock.lock()
        if let existing = cachedScopes {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let home = NSHomeDirectory()
        let fm = FileManager.default
        let excluded: Set<String> = ["Library", "Applications", "Public", "Movies", "Music"]
        var scopes: [String] = []
        if let children = try? fm.contentsOfDirectory(atPath: home) {
            for name in children {
                guard !name.hasPrefix("."), !excluded.contains(name) else { continue }
                let full = (home as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                    scopes.append(full)
                }
            }
        }
        let resolved = scopes.isEmpty ? [home] : scopes
        lock.lock()
        cachedScopes = resolved
        lock.unlock()
        return resolved
    }

    // MARK: - Files Mode 2-Lane Streaming Execution

    private func executeFileSearch(
        tokens: [String],
        limit: Int,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        guard let leafToken = tokens.last else { return }
        let scopes = resolveSearchScopes()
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

        group.enter()
        queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            let hits = self.runFileMDQuery(
                predicate: priorityPredicate,
                scopes: scopes,
                maxRawCount: Self.priorityLaneMaxRawCount,
                expectedGeneration: expectedGeneration
            )
            guard self.isCurrent(expectedGeneration) else { return }

            let ranked = self.mergeAndRankFileHits([hits], tokens: tokens, now: now, limit: limit)
            stateLock.lock()
            priorityHits = hits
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
        queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            let hits = self.runFileMDQuery(
                predicate: broadPredicate,
                scopes: scopes,
                maxRawCount: broadMaxCount,
                expectedGeneration: expectedGeneration
            )
            stateLock.lock()
            broadHits = hits
            broadFinished = true
            stateLock.unlock()
        }

        group.wait()
        guard isCurrent(expectedGeneration) else { return }

        stateLock.lock()
        let pHits = priorityHits
        let bHits = broadHits
        let alreadyStreamed = streamedPaths
        stateLock.unlock()

        let primaryRanked = mergeAndRankFileHits(
            [pHits, bHits],
            tokens: tokens,
            now: now,
            limit: limit
        )
        let cleanPrimaryCount = primaryRanked.reduce(0) {
            $0 + (SpotlightQueryHelper.noisePenalty(forPath: $1.path) == 0 ? 1 : 0)
        }

        if !primaryRanked.isEmpty {
            if cleanPrimaryCount >= 4 {
                storeCache(key: cacheKey, hits: primaryRanked)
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
        let fallbackHits = runFileMDQuery(
            predicate: fallbackPredicate,
            scopes: scopes,
            maxRawCount: Self.fallbackLaneMaxRawCount,
            expectedGeneration: expectedGeneration
        )

        guard isCurrent(expectedGeneration) else { return }

        let finalRanked = mergeAndRankFileHits(
            [primaryRanked, fallbackHits],
            tokens: tokens,
            now: now,
            limit: limit
        )
        storeCache(key: cacheKey, hits: finalRanked)
        if finalRanked.map(\.path) != primaryRanked.map(\.path) || primaryRanked.isEmpty {
            DispatchQueue.main.async { completion(finalRanked) }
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

    private func runFileMDQuery(
        predicate: String,
        scopes: [String],
        maxRawCount: Int,
        expectedGeneration: UInt64
    ) -> [SpotlightFileHit] {
        guard isCurrent(expectedGeneration) else { return [] }

        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            predicate as CFString,
            Self.prefetchAttributes,
            Self.sortAttributes
        ) else {
            return []
        }

        lock.lock()
        if generation != expectedGeneration {
            lock.unlock()
            return []
        }
        activeQueries[expectedGeneration, default: []].append(query)
        lock.unlock()

        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQuerySetMaxCount(query, maxRawCount)

        let ok = MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue))

        lock.lock()
        if var list = activeQueries[expectedGeneration] {
            list.removeAll { $0 === query }
            if list.isEmpty {
                activeQueries.removeValue(forKey: expectedGeneration)
            } else {
                activeQueries[expectedGeneration] = list
            }
        }
        let stillCurrent = (generation == expectedGeneration)
        lock.unlock()

        guard ok, stillCurrent else { return [] }

        let total = MDQueryGetResultCount(query)
        var hits: [SpotlightFileHit] = []
        hits.reserveCapacity(min(total, maxRawCount))

        for i in 0..<total {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            // `kMDItemPath` is locally cached on MDItem (~6ms for 500 items), while all other
            // attributes are read in 0.1ms from Spotlight's prefetched value list (zero per-item XPC).
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }

            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let contentType: String = Self.prefetchedAttribute(query, kMDItemContentType, at: i) ?? ""
            let isDir = (contentType == "public.folder")
            let isApp = (contentType == "com.apple.application-bundle") || url.pathExtension.lowercased() == "app"
            let lastUsedDate: Date? = Self.prefetchedAttribute(query, kMDItemLastUsedDate, at: i)
            let parent = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)

            hits.append(
                SpotlightFileHit(
                    id: "file:\(path)",
                    name: name,
                    path: path,
                    parentDisplayPath: parent,
                    isDirectory: isDir,
                    isApplication: isApp,
                    lastUsedDate: lastUsedDate
                )
            )
        }

        return hits
    }

    // MARK: - All Mode Spotlight `.app` Discovery

    private func executeAppSearch(
        term: String,
        cacheKey: String,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard isCurrentAppSearch(expectedGeneration) else { return }

        let scopes = resolveSearchScopes()
        let escaped = SpotlightQueryHelper.escapeQueryLiteral(term)
        let predicate = "kMDItemContentType == 'com.apple.application-bundle' && (kMDItemFSName == '\(escaped)*'cdw || kMDItemDisplayName == '\(escaped)*'cdw)"

        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            predicate as CFString,
            Self.prefetchAttributes,
            Self.sortAttributes
        ) else {
            return
        }

        lock.lock()
        if appGeneration != expectedGeneration {
            lock.unlock()
            return
        }
        activeAppQueries[expectedGeneration] = query
        lock.unlock()

        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQuerySetMaxCount(query, Self.appLaneMaxRawCount)

        let ok = MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue))

        lock.lock()
        if activeAppQueries[expectedGeneration] === query {
            activeAppQueries.removeValue(forKey: expectedGeneration)
        }
        let stillCurrent = (appGeneration == expectedGeneration)
        lock.unlock()

        guard ok, stillCurrent else { return }

        let total = MDQueryGetResultCount(query)
        let fm = FileManager.default
        var discovered: [IndexedApp] = []
        discovered.reserveCapacity(min(total, Self.appLaneMaxRawCount))

        for i in 0..<total {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let rawPath = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  rawPath.lowercased().hasSuffix(".app"), fm.fileExists(atPath: rawPath) else { continue }
            if SpotlightQueryHelper.isExcludedSpotlightPath(rawPath) { continue }
            let url = LauncherAppDiscovery.resolvedApplication(URL(fileURLWithPath: rawPath))
            let path = url.path
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }
            let rawName = url.deletingPathExtension().lastPathComponent
            let mdDisplay: String = Self.prefetchedAttribute(query, kMDItemDisplayName, at: i) ?? rawName
            let localized = mdDisplay.hasSuffix(".app")
                ? String(mdDisplay.dropLast(4))
                : mdDisplay
            let displayDir = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)

            discovered.append(
                IndexedApp(
                    id: "app:\(path)",
                    name: rawName,
                    localizedName: localized,
                    path: path,
                    subtitle: displayDir,
                    kind: .application,
                    keywords: [], origin: "Spotlight"
                )
            )
        }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        var didChange = false
        lock.lock()
        storeAppQueryCacheLocked(key: cacheKey, now: nowUptime)
        for app in discovered {
            if discoveredAppsByPath[app.path] == nil {
                didChange = true
            }
            discoveredAppsByPath[app.path] = app
        }
        if discoveredAppsByPath.count > Self.maxDiscoveredApps {
            let overflow = discoveredAppsByPath.count - Self.maxDiscoveredApps
            for key in discoveredAppsByPath.keys.prefix(overflow) {
                discoveredAppsByPath.removeValue(forKey: key)
            }
        }
        lock.unlock()

        guard isCurrentAppSearch(expectedGeneration) else { return }
        if didChange {
            DispatchQueue.main.async { completion(true) }
        }
    }

    // MARK: - Helpers

    private static func prefetchedAttribute<T>(_ query: MDQuery, _ attr: CFString, at index: CFIndex) -> T? {
        guard let raw = MDQueryGetAttributeValueOfResultAtIndex(query, attr, index) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? T
    }

    private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGeneration
    }

    private func isCurrentAppSearch(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return appGeneration == expectedGeneration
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

    private func storeAppQueryCacheLocked(key: String, now: TimeInterval) {
        if recentAppQueryCache.count >= Self.maxCacheEntries {
            if let oldestKey = recentAppQueryCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                recentAppQueryCache.removeValue(forKey: oldestKey)
            }
        }
        recentAppQueryCache[key] = AppQueryCacheEntry(timestamp: now)
    }
}
