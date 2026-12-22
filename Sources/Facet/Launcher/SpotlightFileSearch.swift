import CoreServices
import Foundation

struct SpotlightFileHit: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let parentDisplayPath: String
    let isDirectory: Bool
}

/// On-demand, zero-background-cost Spotlight file search using CoreServices MDQuery.
/// Never runs while the launcher is closed; debounces and cancels previous queries on every keystroke.
final class SpotlightFileSearch {
    private let queue = DispatchQueue(label: "facet.launcher.spotlight", qos: .userInitiated)
    private let lock = NSLock()
    private var activeQuery: MDQuery?
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    /// Explicit user scopes excluding ~/Library & hidden dot-directories so Spotlight responds in ~15-30ms
    /// without polluting results with app caches or build artifacts.
    private lazy var searchScopes: [String] = {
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
        return scopes.isEmpty ? [home] : scopes
    }()

    func cancel() {
        lock.lock()
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        let q = activeQuery
        activeQuery = nil
        lock.unlock()
        if let q {
            MDQueryStop(q)
        }
    }

    func search(
        term rawTerm: String,
        limit: Int = 12,
        debounceMs: Int = 90,
        completion: @escaping @Sendable ([SpotlightFileHit]) -> Void
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        guard term.count >= 2 else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        lock.lock()
        let myGen = generation
        lock.unlock()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let hits = self.execute(term: term, limit: limit, expectedGeneration: myGen)
            self.lock.lock()
            let stillCurrent = (self.generation == myGen)
            self.lock.unlock()
            if stillCurrent {
                DispatchQueue.main.async { completion(hits) }
            }
        }

        lock.lock()
        pendingWork = work
        lock.unlock()

        queue.asyncAfter(deadline: .now() + .milliseconds(debounceMs), execute: work)
    }

    private func execute(term: String, limit: Int, expectedGeneration: UInt64) -> [SpotlightFileHit] {
        let escaped = escapeQueryLiteral(term)
        // Prefer filename match and exclude application bundles (already served instantaneously from AppIndexService)
        let predicate = "(kMDItemFSName == '*\(escaped)*'cd || kMDItemDisplayName == '*\(escaped)*'cd) && kMDItemContentType != 'com.apple.application-bundle'"

        guard let query = MDQueryCreate(kCFAllocatorDefault, predicate as CFString, nil, nil) else {
            return []
        }

        lock.lock()
        if generation != expectedGeneration {
            lock.unlock()
            return []
        }
        activeQuery = query
        lock.unlock()

        MDQuerySetSearchScope(query, searchScopes as CFArray, 0)
        // Fetch slightly more than limit so we can rank prefix matches and filter noisy paths (.git/node_modules/.build)
        MDQuerySetMaxCount(query, max(limit * 3, 36))

        let ok = MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue))

        lock.lock()
        if activeQuery === query {
            activeQuery = nil
        }
        let cancelled = (generation != expectedGeneration)
        lock.unlock()

        guard ok, !cancelled else { return [] }

        let total = MDQueryGetResultCount(query)
        let lowerTerm = term.lowercased()
        var scored: [(hit: SpotlightFileHit, rank: Int)] = []
        scored.reserveCapacity(min(total, 40))

        for i in 0..<total {
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if isNoisyPath(path) { continue }

            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let contentType = MDItemCopyAttribute(item, kMDItemContentType) as? String ?? ""
            let isDir = (contentType == "public.folder")

            let parent = AppIndexService.abbreviatePath(url.deletingLastPathComponent().path)
            var rank = 0
            if lowerName == lowerTerm { rank += 1000 }
            else if lowerName.hasPrefix(lowerTerm) { rank += 500 }
            else if lowerName.contains(lowerTerm) { rank += 200 }
            if isDir { rank += 30 }
            // Prefer shallower paths (closer to Desktop/Documents/Downloads/repo roots)
            let depth = path.split(separator: "/").count
            rank -= depth * 12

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

        return Array(scored.prefix(limit).map(\.hit))
    }

    private func escapeQueryLiteral(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\\", "'", "\"", "*":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    private func isNoisyPath(_ path: String) -> Bool {
        path.contains("/.git/")
            || path.contains("/node_modules/")
            || path.contains("/.build/")
            || path.contains("/DerivedData/")
            || path.contains("/__pycache__/")
            || path.contains("/.venv/")
    }
}
