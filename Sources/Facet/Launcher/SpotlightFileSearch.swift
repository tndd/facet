import CoreServices
import Foundation
import FacetCore

struct SpotlightFileHit: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let parentDisplayPath: String
    let isDirectory: Bool
    let isApplication: Bool
    let lastUsedDate: Date?
}

/// Low-latency, zero-background-cost Spotlight search using CoreServices MDQuery.
/// - Zero idle cost when launcher is closed (no timers, no background indexing).
/// - Files mode uses a 2-lane parallel query:
///   - Lane A (priority): exact name matches & word-prefix folders (`maxRawCount: 150`) so real project folders
///     never get crowded out even when thousands of build artifacts share the same prefix.
///   - Lane B (broad): word-prefix (`cdw`) matches (`maxRawCount: 500`), falling back to `*term*` only when
///     fewer than 4 clean (non-noisy) hits are found.
/// - Noisy build/cache artifacts are demoted by `SpotlightQueryHelper.noisePenalty` rather than hard-dropped,
///   while `dist/` stays unpenalized and `.app/` internal files / `.Trash/` are excluded.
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
    private static let broadLaneMaxRawCount = 500
    private static let fallbackLaneMaxRawCount = 300
    private static let appLaneMaxRawCount = 80

    private static let prefetchAttributes: CFArray = [
        kMDItemPath!,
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

    func cancelAll() {
        cancel()
        cancelAppSearch()
    }

    /// Returns cached hits synchronously if this exact term was searched within the last 30 seconds.
    func cachedResults(for rawTerm: String) -> [SpotlightFileHit]? {
        let key = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard key.count >= 2 else { return nil }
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

    /// Searches home-scoped Spotlight files using the 2-lane strategy (priority exact/folder + broad word-prefix).
    /// Returns up to `candidatePoolSize` pre-ranked hits so the caller can apply live frecency/query-latch ranking.
    func search(
        term rawTerm: String,
        limit: Int = 40,
        debounceMs: Int = 15,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        guard term.count >= 2 else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        let poolLimit = max(limit, 40)
        if let cached = cachedResults(for: term) {
            DispatchQueue.main.async { completion(Array(cached.prefix(poolLimit))) }
            return
        }

        lock.lock()
        let myGen = generation
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.executeFileSearch(term: term, limit: poolLimit, expectedGeneration: myGen, completion: completion)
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
        debounceMs: Int = 25,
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

    // MARK: - Files Mode 2-Lane Execution

    private func executeFileSearch(
        term: String,
        limit: Int,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let scopes = resolveSearchScopes()
        let escaped = SpotlightQueryHelper.escapeQueryLiteral(term)
        let lowerTerm = term.lowercased()
        let now = Date()

        // Lane A (Priority): exact name matches + word-prefix folders so project dirs (e.g. ~/repo/dev/arch)
        // are never crowded out by thousands of intermediate build files.
        let priorityPredicate = "((kMDItemFSName == '\(escaped)'cd || kMDItemDisplayName == '\(escaped)'cd) || ((kMDItemFSName == '\(escaped)*'cdw || kMDItemDisplayName == '\(escaped)*'cdw) && kMDItemContentType == 'public.folder'))"

        // Lane B (Broad): word-boundary prefix match (`cdw`) with generous cap.
        let broadPredicate = "(kMDItemFSName == '\(escaped)*'cdw || kMDItemDisplayName == '\(escaped)*'cdw)"

        let group = DispatchGroup()
        var priorityHits: [SpotlightFileHit] = []
        var broadHits: [SpotlightFileHit] = []

        group.enter()
        queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            priorityHits = self.runFileMDQuery(
                predicate: priorityPredicate,
                scopes: scopes,
                maxRawCount: Self.priorityLaneMaxRawCount,
                expectedGeneration: expectedGeneration
            )
        }

        group.enter()
        queue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            broadHits = self.runFileMDQuery(
                predicate: broadPredicate,
                scopes: scopes,
                maxRawCount: Self.broadLaneMaxRawCount,
                expectedGeneration: expectedGeneration
            )
        }

        group.wait()
        guard isCurrent(expectedGeneration) else { return }

        let primaryRanked = mergeAndRankFileHits(
            [priorityHits, broadHits],
            lowerTerm: lowerTerm,
            now: now,
            limit: limit
        )
        let cleanPrimaryCount = primaryRanked.reduce(0) {
            $0 + (SpotlightQueryHelper.noisePenalty(forPath: $1.path) == 0 ? 1 : 0)
        }

        // Deliver primary results immediately with zero wait for fallback.
        if !primaryRanked.isEmpty {
            if cleanPrimaryCount >= 4 {
                storeCache(term: lowerTerm, hits: primaryRanked)
            }
            DispatchQueue.main.async { completion(primaryRanked) }
        }

        // Run slower mid-word `*term*` fallback only when fewer than 4 clean hits were found.
        guard cleanPrimaryCount < 4 else { return }

        let fallbackPredicate = "(kMDItemFSName == '*\(escaped)*'cd || kMDItemDisplayName == '*\(escaped)*'cd)"
        let fallbackHits = runFileMDQuery(
            predicate: fallbackPredicate,
            scopes: scopes,
            maxRawCount: Self.fallbackLaneMaxRawCount,
            expectedGeneration: expectedGeneration
        )

        guard isCurrent(expectedGeneration) else { return }

        let finalRanked = mergeAndRankFileHits(
            [primaryRanked, fallbackHits],
            lowerTerm: lowerTerm,
            now: now,
            limit: limit
        )
        storeCache(term: lowerTerm, hits: finalRanked)
        DispatchQueue.main.async { completion(finalRanked) }
    }

    private func mergeAndRankFileHits(
        _ batches: [[SpotlightFileHit]],
        lowerTerm: String,
        now: Date,
        limit: Int
    ) -> [SpotlightFileHit] {
        var seen = Set<String>()
        var scored: [(hit: SpotlightFileHit, rank: Int)] = []
        scored.reserveCapacity(batches.reduce(0) { $0 + $1.count })

        for batch in batches {
            for hit in batch where seen.insert(hit.path).inserted {
                let rank = SpotlightQueryHelper.rankFileHit(
                    name: hit.name,
                    path: hit.path,
                    isDirectory: hit.isDirectory,
                    lowerTerm: lowerTerm,
                    lastUsedDate: hit.lastUsedDate,
                    frecencyBonus: 0,
                    now: now
                )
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
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }

            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let contentType = MDItemCopyAttribute(item, kMDItemContentType) as? String ?? ""
            let isDir = (contentType == "public.folder")
            let isApp = (contentType == "com.apple.application-bundle") || url.pathExtension.lowercased() == "app"
            let lastUsedDate = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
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
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }
            guard path.hasSuffix(".app"), fm.fileExists(atPath: path) else { continue }

            let url = URL(fileURLWithPath: path)
            let rawName = url.deletingPathExtension().lastPathComponent
            let mdDisplay = (MDItemCopyAttribute(item, kMDItemDisplayName) as? String) ?? rawName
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
                    keywords: []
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
        // Keep session cache bounded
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

    private func storeCache(term: String, hits: [SpotlightFileHit]) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if recentCache.count >= Self.maxCacheEntries {
            if let oldestKey = recentCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                recentCache.removeValue(forKey: oldestKey)
            }
        }
        recentCache[term] = CacheEntry(timestamp: now, hits: hits)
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
