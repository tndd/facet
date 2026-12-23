import Foundation

// MARK: - Note Color

public enum NoteColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case neutral
    case coral
    case yellow
    case green
    case teal
    case blue
    case purple
    case pink

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .neutral: return "デフォルト"
        case .coral:   return "コーラル"
        case .yellow:  return "イエロー"
        case .green:   return "グリーン"
        case .teal:    return "ティール"
        case .blue:    return "ブルー"
        case .purple:  return "パープル"
        case .pink:    return "ピンク"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? Self.neutral.rawValue
        self = NoteColor(rawValue: raw) ?? .neutral
    }
}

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

// MARK: - Note Item & Versioned Snapshot

public struct NoteItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String
    public var color: NoteColor
    public var labels: [String]
    public var isPinned: Bool
    public var isFloating: Bool
    public var isArchived: Bool
    public var trashedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public var isTrashed: Bool { trashedAt != nil }

    public init(
        id: UUID = UUID(),
        title: String = "",
        body: String = "",
        color: NoteColor = .neutral,
        labels: [String] = [],
        isPinned: Bool = false,
        isFloating: Bool = false,
        isArchived: Bool = false,
        trashedAt: Date? = nil,
        createdAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.color = color
        self.labels = labels
        self.isPinned = isPinned
        self.isFloating = isFloating
        self.isArchived = isArchived
        self.trashedAt = trashedAt
        self.createdAt = createdAt ?? updatedAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        color = try c.decodeIfPresent(NoteColor.self, forKey: .color) ?? .neutral
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isFloating = try c.decodeIfPresent(Bool.self, forKey: .isFloating) ?? false
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
        let updated = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        updatedAt = updated
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? updated
    }

    public var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var plainTextForClipboard: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty { return trimmedBody }
        if trimmedBody.isEmpty { return trimmedTitle }
        return "\(trimmedTitle)\n\n\(trimmedBody)"
    }
}

public struct NotesSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var managedLabels: [String]
    public var notes: [NoteItem]

    public init(version: Int = 2, managedLabels: [String] = [], notes: [NoteItem] = []) {
        self.version = version
        self.managedLabels = managedLabels
        self.notes = notes
    }

    /// Decodes either the v2 `NotesSnapshot` envelope or a legacy v1 `[NoteItem]` array.
    public static func decodeFlexible(from data: Data) throws -> NotesSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let snapshot = try? decoder.decode(NotesSnapshot.self, from: data) {
            return snapshot
        }
        let legacyNotes = try decoder.decode([NoteItem].self, from: data)
        var discovered: [String] = []
        var seen: Set<String> = []
        for note in legacyNotes {
            for lbl in note.labels {
                let key = lbl.lowercased()
                if !seen.contains(key) {
                    seen.insert(key)
                    discovered.append(lbl)
                }
            }
        }
        return NotesSnapshot(version: 2, managedLabels: discovered, notes: legacyNotes)
    }
}

// MARK: - Sidebar Navigation Scope & Single-Pass Query Engine

public enum NotesBoardScope: Hashable, Sendable {
    case notes
    case floating
    case label(String)
    case color(NoteColor)
    case archive
    case trash
}

public struct PartitionedNotes: Equatable, Sendable {
    public let pinned: [NoteItem]
    public let others: [NoteItem]
    public let archived: [NoteItem]

    public var isEmpty: Bool { pinned.isEmpty && others.isEmpty && archived.isEmpty }
    public var totalCount: Int { pinned.count + others.count + archived.count }

    public init(pinned: [NoteItem], others: [NoteItem], archived: [NoteItem] = []) {
        self.pinned = pinned
        self.others = others
        self.archived = archived
    }
}

public enum NoteQueryEngine {
    /// Filters and partitions notes in a single pass for any sidebar scope,
    /// search text (matches title, body, and `#label`), and color filter.
    public static func filterAndPartition(
        notes: [NoteItem],
        scope: NotesBoardScope = .notes,
        searchText: String = "",
        colorFilter: NoteColor? = nil,
        floatingOnly: Bool = false
    ) -> PartitionedNotes {
        let rawQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = rawQuery.lowercased()
        let labelQuery = rawQuery.hasPrefix("#") ? String(rawQuery.dropFirst()).lowercased() : query

        var pinned: [NoteItem] = []
        var others: [NoteItem] = []
        var archived: [NoteItem] = []

        for note in notes {
            // Scope gate
            switch scope {
            case .notes:
                if note.isTrashed || note.isArchived { continue }
            case .floating:
                if note.isTrashed || !note.isFloating { continue }
            case .label(let target):
                if note.isTrashed { continue }
                if !note.labels.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) {
                    continue
                }
            case .color(let targetColor):
                if note.isTrashed || note.color != targetColor { continue }
            case .archive:
                if note.isTrashed || !note.isArchived { continue }
            case .trash:
                if !note.isTrashed { continue }
            }

            if floatingOnly && !note.isFloating { continue }
            if let colorFilter, note.color != colorFilter { continue }

            if !query.isEmpty {
                let matchesTitle = note.title.lowercased().contains(query)
                let matchesBody = note.body.lowercased().contains(query)
                let matchesLabel = !labelQuery.isEmpty && note.labels.contains { $0.lowercased().contains(labelQuery) }
                if !matchesTitle && !matchesBody && !matchesLabel { continue }
            }

            switch scope {
            case .notes:
                if note.isPinned {
                    pinned.append(note)
                } else {
                    others.append(note)
                }
            case .label, .color:
                if note.isArchived {
                    archived.append(note)
                } else if note.isPinned {
                    pinned.append(note)
                } else {
                    others.append(note)
                }
            case .floating, .archive, .trash:
                others.append(note)
            }
        }

        let byRecency: (NoteItem, NoteItem) -> Bool = { lhs, rhs in
            if scope == .trash, let lt = lhs.trashedAt, let rt = rhs.trashedAt, lt != rt {
                return lt > rt
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.createdAt > rhs.createdAt
        }
        pinned.sort(by: byRecency)
        others.sort(by: byRecency)
        archived.sort(by: byRecency)

        return PartitionedNotes(pinned: pinned, others: others, archived: archived)
    }
}
