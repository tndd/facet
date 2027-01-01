import CoreServices
import FacetCore
import Foundation

/// MDQuery を同期実行する。ファイル検索とアプリ検索で、検索範囲と同時実行数の上限を共有する。
final class SpotlightQueryRunner: @unchecked Sendable {
    /// 検索結果の 1 件。値は読んだときに取り出す。
    struct Row {
        fileprivate let query: MDQuery
        fileprivate let index: CFIndex

        /// `kMDItemPath` is locally cached on MDItem (~6ms for 500 items), while all other
        /// attributes are read in 0.1ms from Spotlight's prefetched value list (zero per-item XPC).
        var path: String? {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            return MDItemCopyAttribute(item, kMDItemPath) as? String
        }
        var displayName: String? { attribute(kMDItemDisplayName) }
        var contentType: String? { attribute(kMDItemContentType) }
        var lastUsedDate: Date? { attribute(kMDItemLastUsedDate) }

        private func attribute<T>(_ name: CFString) -> T? {
            guard let raw = MDQueryGetAttributeValueOfResultAtIndex(query, name, index) else { return nil }
            return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? T
        }
    }

    let queue = DispatchQueue(label: "facet.launcher.spotlight", qos: .userInitiated, attributes: .concurrent)
    /// Bounds concurrent synchronous MDQuery executions to avoid flooding mds_stores and thread pools.
    private let semaphore = DispatchSemaphore(value: 3)
    private let lock = NSLock()
    private var cachedScopes: (fetchedAt: TimeInterval, scopes: [String])?

    private static let scopesTTL: TimeInterval = 180.0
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
            _ = self?.searchScopes()
        }
    }

    /// - Returns: 途中で不要になったか、検索を実行できなかったときは nil。
    func run<T>(predicate: String, maxCount: Int, isCurrent: () -> Bool, transform: (Row) -> T?) -> [T]? {
        guard isCurrent() else { return nil }
        let scopes = searchScopes()
        semaphore.wait()
        defer { semaphore.signal() }
        guard isCurrent() else { return nil }

        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            predicate as CFString,
            Self.prefetchAttributes,
            Self.sortAttributes
        ) else {
            return nil
        }
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQuerySetMaxCount(query, maxCount)

        // Never call MDQueryStop across threads on a synchronously executing MDQuery;
        // check generation before and after execution instead.
        let ok = MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue))
        guard ok, isCurrent() else { return nil }

        return (0..<MDQueryGetResultCount(query)).compactMap { transform(Row(query: query, index: $0)) }
    }

    private func searchScopes() -> [String] {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let existing = lock.withLock({ cachedScopes }), nowUptime - existing.fetchedAt <= Self.scopesTTL {
            return existing.scopes
        }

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
        lock.withLock { cachedScopes = (nowUptime, resolved) }
        return resolved
    }
}
