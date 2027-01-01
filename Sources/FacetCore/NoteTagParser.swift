import Foundation

// MARK: - Hashtag Parser (`#tag` without space; ignores Markdown `# Heading`)

public enum NoteTagParser {
    /// Normalizes a label name by trimming whitespace and stripping any leading `#`.
    public static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") {
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let tagDelimiters: Set<Character> = [
        "#", ",", ".", "、", "。", "!", "?", "！", "？", ":", ";", "：", "；",
        "(", ")", "（", "）", "[", "]", "【", "】", "「", "」", "『", "』",
        "{", "}", "<", ">", "\"", "'", "`", "・"
    ]

    private static func isTagBoundaryChar(_ ch: Character) -> Bool {
        ch.isWhitespace || tagDelimiters.contains(ch)
    }

    /// Extracts deduplicated `#tag` labels in order of appearance.
    /// Ignores Markdown headings like `# 前提` (where whitespace follows `#`)
    /// and mid-word `#` like `C#` or URL fragments `example.com#section`.
    public static func extractTags(from text: String) -> [String] {
        guard text.contains("#") else { return [] }
        var tags: [String] = []
        var seen: Set<String> = []

        let chars = Array(text)
        let count = chars.count
        var i = 0

        while i < count {
            if chars[i] == "#" {
                let validBoundary = (i == 0) || chars[i - 1].isWhitespace
                if validBoundary && i + 1 < count && !isTagBoundaryChar(chars[i + 1]) {
                    var j = i + 1
                    while j < count && !isTagBoundaryChar(chars[j]) {
                        j += 1
                    }
                    let token = String(chars[(i + 1)..<j])
                    if !token.isEmpty {
                        let key = token.lowercased()
                        if !seen.contains(key) {
                            seen.insert(key)
                            tags.append(token)
                        }
                    }
                    i = j
                    continue
                }
            }
            i += 1
        }
        return tags
    }

    /// Parses quick-note input (e.g. `"牛乳を買う #買い物 #今日"`), returning extracted tags
    /// and cleaned body text with standalone `#tag` tokens stripped (preserving original body if stripping would empty it).
    public static func parseQuickNote(_ raw: String) -> (body: String, tags: [String]) {
        let tags = extractTags(from: raw)
        guard !tags.isEmpty else {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }

        let lines = raw.components(separatedBy: "\n")
        var cleanedLines: [String] = []

        for line in lines {
            // 段落の空行や字下げは残し、タグだけだった行を取り除く。
            guard !extractTags(from: line).isEmpty else {
                cleanedLines.append(line)
                continue
            }
            let stripped = stripInlineHashtags(from: line)
            if !stripped.isEmpty {
                cleanedLines.append(stripped)
            }
        }

        let cleanedBody = cleanedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanedBody.isEmpty {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), tags)
        }
        return (cleanedBody, tags)
    }

    /// Returns the partial `#prefix` currently being typed at the end of `text` (for live suggestions), if any.
    public static func trailingTagPrefix(in text: String) -> String? {
        guard !text.isEmpty, let last = text.last, !last.isWhitespace else { return nil }
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev].isWhitespace { break }
            idx = prev
        }
        let token = text[idx..<text.endIndex]
        guard token.hasPrefix("#") else { return nil }
        let body = String(token.dropFirst())
        if body.contains(where: { isTagBoundaryChar($0) }) { return nil }
        return body
    }

    /// Removes case-insensitive duplicates while normalizing each label and preserving first-seen order.
    public static func deduplicatedLabels(_ rawLabels: [String]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        for raw in rawLabels {
            let norm = normalize(raw)
            guard !norm.isEmpty else { continue }
            let key = norm.lowercased()
            if seen.insert(key).inserted {
                out.append(norm)
            }
        }
        return out
    }

    /// Strips a trailing `#prefix` token (when `trailingTagPrefix(in:)` is active) cleanly.
    public static func strippingTrailingTagPrefix(from text: String) -> String {
        guard trailingTagPrefix(in: text) != nil else { return text }
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev].isWhitespace { break }
            idx = prev
        }
        guard idx < text.endIndex, text[idx] == "#" else { return text }
        return String(text[..<idx]).trimmingCharacters(in: .whitespaces)
    }

    private static func stripInlineHashtags(from line: String) -> String {
        let chars = Array(line)
        let count = chars.count
        var out: [Character] = []
        var i = 0

        while i < count {
            if chars[i] == "#" {
                let validBoundary = (i == 0) || chars[i - 1].isWhitespace
                if validBoundary && i + 1 < count && !isTagBoundaryChar(chars[i + 1]) {
                    var j = i + 1
                    while j < count && !isTagBoundaryChar(chars[j]) {
                        j += 1
                    }
                    // Also swallow one preceding space if present to avoid double spaces
                    if let last = out.last, last == " " {
                        out.removeLast()
                    }
                    i = j
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }

        return String(out).trimmingCharacters(in: .whitespaces)
    }
}
