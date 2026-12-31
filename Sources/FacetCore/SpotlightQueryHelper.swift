import Foundation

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
