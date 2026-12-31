import Foundation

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
