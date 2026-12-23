import CoreServices
import Foundation
import FacetCore

struct SpotlightFileHit: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let parentDisplayPath: String
    let isDirectory: Bool
}

/// Low-latency, zero-background-cost Spotlight file search using CoreServices MDQuery.
/// - Zero idle cost when launcher is closed (no timers, no background indexing).
/// - Uses word-prefix (`cdw`) queries with attribute prefetching & `kMDItemLastUsedDate` sorting (~20-30ms, matching Alfred).
/// - Falls back to substring (`*term*`) only when word-prefix yields too few results.
/// - Uses a concurrent queue + generation counter so typing never stalls behind an older query.
/// - Caches recent query results briefly (30s, max 16 entries) for instant Backspace/refinement responses.
final class SpotlightFileSearch {
    private struct CacheEntry {
        let timestamp: TimeInterval
        let hits: [SpotlightFileHit]
    }

    private let queue = DispatchQueue(label: "facet.launcher.spotlight", qos: .userInteractive, attributes: .concurrent)
    private let lock = NSLock()
    private var activeQueries: [UInt64: MDQuery] = [:]
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var cachedScopes: [String]?
    private var recentCache: [String: CacheEntry] = [:]

    private static let cacheTTL: TimeInterval = 30.0
    private static let maxCacheEntries = 16
    private static let prefetchAttributes: CFArray = [kMDItemPath!, kMDItemFSName!, kMDItemContentType!] as CFArray
    private static let sortAttributes: CFArray = [kMDItemLastUsedDate!] as CFArray

    init() {
        // Pre-resolve home directory scopes once off the main thread so the first file query has zero FS scan overhead.
        queue.async { [weak self] in
            _ = self?.resolveSearchScopes()
        }
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        let running = Array(activeQueries.values)
        activeQueries.removeAll()
        lock.unlock()
        for q in running {
            MDQueryStop(q)
        }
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

    func search(
        term rawTerm: String,
        limit: Int = 12,
        debounceMs: Int = 15,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        guard term.count >= 2 else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        if let cached = cachedResults(for: term) {
            DispatchQueue.main.async { completion(Array(cached.prefix(limit))) }
            return
        }

        lock.lock()
        let myGen = generation
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.executeSearch(term: term, limit: limit, expectedGeneration: myGen, completion: completion)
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

    private func executeSearch(
        term: String,
        limit: Int,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let scopes = resolveSearchScopes()
        let escaped = SpotlightQueryHelper.escapeQueryLiteral(term)
        let lowerTerm = term.lowercased()

        // Fast Pass: word-boundary prefix match (`cdw`) hits Spotlight's inverted index in ~20-30ms.
        let fastPredicate = "(kMDItemFSName == '\(escaped)*'cdw || kMDItemDisplayName == '\(escaped)*'cdw) && kMDItemContentType != 'com.apple.application-bundle'"
        let fastHits = runMDQuery(
            predicate: fastPredicate,
            scopes: scopes,
            maxRawCount: max(limit * 3, 36),
            lowerTerm: lowerTerm,
            expectedGeneration: expectedGeneration
        )

        guard isCurrent(expectedGeneration) else { return }

        // Deliver fast-pass hits immediately if we found any (zero wait for fallback!)
        if !fastHits.isEmpty {
            let sliced = Array(fastHits.prefix(limit))
            if fastHits.count >= min(limit, 4) {
                storeCache(term: lowerTerm, hits: sliced)
            }
            DispatchQueue.main.async { completion(sliced) }
        }

        // Only run the slower mid-word `*term*` scan when word-prefix returned fewer than 4 hits.
        guard fastHits.count < 4 else { return }

        let fallbackPredicate = "(kMDItemFSName == '*\(escaped)*'cd || kMDItemDisplayName == '*\(escaped)*'cd) && kMDItemContentType != 'com.apple.application-bundle'"
        let fallbackHits = runMDQuery(
            predicate: fallbackPredicate,
            scopes: scopes,
            maxRawCount: max(limit * 3, 36),
            lowerTerm: lowerTerm,
            expectedGeneration: expectedGeneration
        )

        guard isCurrent(expectedGeneration) else { return }

        var merged = fastHits
        var seen = Set(fastHits.map(\.path))
        for hit in fallbackHits where seen.insert(hit.path).inserted {
            merged.append(hit)
        }
        let finalHits = Array(merged.prefix(limit))
        storeCache(term: lowerTerm, hits: finalHits)
        DispatchQueue.main.async { completion(finalHits) }
    }

    private func runMDQuery(
        predicate: String,
        scopes: [String],
        maxRawCount: Int,
        lowerTerm: String,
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
        activeQueries[expectedGeneration] = query
        lock.unlock()

        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQuerySetMaxCount(query, maxRawCount)

        let ok = MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue))

        lock.lock()
        if activeQueries[expectedGeneration] === query {
            activeQueries.removeValue(forKey: expectedGeneration)
        }
        let stillCurrent = (generation == expectedGeneration)
        lock.unlock()

        guard ok, stillCurrent else { return [] }

        let total = MDQueryGetResultCount(query)
        var scored: [(hit: SpotlightFileHit, rank: Int)] = []
        scored.reserveCapacity(min(total, maxRawCount))

        for i in 0..<total {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if SpotlightQueryHelper.isNoisyPath(path) { continue }

            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let contentType = MDItemCopyAttribute(item, kMDItemContentType) as? String ?? ""
            let isDir = (contentType == "public.folder")

            let parent = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)
            let rank = SpotlightQueryHelper.rankFileHit(name: name, path: path, isDirectory: isDir, lowerTerm: lowerTerm)

            scored.append((
                SpotlightFileHit(
                    id: "file:\(path)",
                    name: name,
                    path: path,
                    parentDisplayPath: parent,
                    isDirectory: isDir
                ),
                rank
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.hit.name.localizedCaseInsensitiveCompare(rhs.hit.name) == .orderedAscending
        }

        return scored.map(\.hit)
    }

    private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGeneration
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
}
