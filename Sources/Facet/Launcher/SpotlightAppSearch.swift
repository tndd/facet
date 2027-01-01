import FacetCore
import Foundation

/// 標準の場所にないアプリ（`~/repo/dev/*/dist/*.app` など）を Spotlight で探し、起動中は覚えておく。
final class SpotlightAppSearch {
    private let runner: SpotlightQueryRunner
    private let lock = NSLock()
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var appsByPath: [String: (app: IndexedApp, lastSeen: TimeInterval)] = [:]
    /// 検索語と、最後に検索した時刻。
    private var recentQueries: [String: TimeInterval] = [:]

    private static let cacheTTL: TimeInterval = 30.0
    private static let maxQueries = 24
    private static let maxApps = 128
    private static let maxRawCount = 80

    init(runner: SpotlightQueryRunner) {
        self.runner = runner
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        lock.unlock()
    }

    func invalidate(path: String) {
        lock.lock()
        defer { lock.unlock() }
        appsByPath.removeValue(forKey: path)
        recentQueries.removeAll()
    }

    /// Returns custom `.app` bundles previously discovered via Spotlight during this session (0ms in-memory).
    func cachedApps() -> [IndexedApp] {
        lock.lock()
        defer { lock.unlock() }
        return appsByPath.values.map(\.app)
    }

    /// On-demand Spotlight `.app` search for All mode (e.g. finds `~/repo/dev/arch/dist/Arch.app`).
    /// Calls `completion(true)` on the main thread if new apps were added to the session cache.
    func search(
        term rawTerm: String,
        debounceMs: Int = 20,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        guard term.count >= 2 else { return }

        let key = term.lowercased()
        let nowUptime = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let entry = recentQueries[key], nowUptime - entry <= Self.cacheTTL {
            lock.unlock()
            return
        }
        let myGen = generation
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.execute(term: term, cacheKey: key, expectedGeneration: myGen, completion: completion)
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

    private func execute(
        term: String,
        cacheKey: String,
        expectedGeneration: UInt64,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let escaped = SpotlightQueryHelper.escapeQueryLiteral(term)
        let predicate = "kMDItemContentType == 'com.apple.application-bundle' && (kMDItemFSName == '\(escaped)*'cdw || kMDItemDisplayName == '\(escaped)*'cdw)"
        guard let discovered = runner.run(
            predicate: predicate,
            maxCount: Self.maxRawCount,
            isCurrent: { self.isCurrent(expectedGeneration) },
            transform: Self.app
        ) else { return }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        var didChange = false
        lock.lock()
        storeQueryLocked(key: cacheKey, now: nowUptime)
        for app in discovered {
            if appsByPath[app.path] == nil {
                didChange = true
            }
            appsByPath[app.path] = (app, nowUptime)
        }
        if appsByPath.count > Self.maxApps {
            let overflow = appsByPath.count - Self.maxApps
            let oldestKeys = appsByPath
                .sorted { $0.value.lastSeen < $1.value.lastSeen }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                appsByPath.removeValue(forKey: key)
            }
        }
        lock.unlock()

        guard isCurrent(expectedGeneration) else { return }
        if didChange {
            DispatchQueue.main.async { completion(true) }
        }
    }

    private static func app(_ row: SpotlightQueryRunner.Row) -> IndexedApp? {
        guard let rawPath = row.path, rawPath.lowercased().hasSuffix(".app"),
              FileManager.default.fileExists(atPath: rawPath),
              !SpotlightQueryHelper.isExcludedSpotlightPath(rawPath) else { return nil }
        let url = LauncherAppDiscovery.resolvedApplication(URL(fileURLWithPath: rawPath))
        let path = url.path
        if SpotlightQueryHelper.isExcludedSpotlightPath(path) { return nil }
        let rawName = url.deletingPathExtension().lastPathComponent
        let display = row.displayName ?? rawName
        return IndexedApp(
            id: "app:\(path)",
            name: rawName,
            localizedName: display.hasSuffix(".app") ? String(display.dropLast(4)) : display,
            path: path,
            subtitle: LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path),
            kind: .application,
            keywords: [], origin: "Spotlight"
        )
    }

    private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGeneration
    }

    private func storeQueryLocked(key: String, now: TimeInterval) {
        if recentQueries.count >= Self.maxQueries {
            if let oldestKey = recentQueries.min(by: { $0.value < $1.value })?.key {
                recentQueries.removeValue(forKey: oldestKey)
            }
        }
        recentQueries[key] = now
    }
}
