import Foundation

// MARK: - Note Color

public enum NoteColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case neutral
    case red
    case orange
    case yellow
    case green
    case blue
    case purple
    case gray

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .neutral: return "デフォルト"
        case .red:     return "レッド"
        case .orange:  return "オレンジ"
        case .yellow:  return "イエロー"
        case .green:   return "グリーン"
        case .blue:    return "ブルー"
        case .purple:  return "パープル"
        case .gray:    return "グレイ"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? Self.neutral.rawValue
        if let exact = NoteColor(rawValue: raw) {
            self = exact
            return
        }
        // Backward-compatible migration from the previous Keep-style palette keys.
        switch raw {
        case "coral": self = .red
        case "teal":  self = .blue
        case "pink":  self = .purple
        default:      self = .neutral
        }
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
        let discovered = NoteTagParser.deduplicatedLabels(legacyNotes.flatMap(\.labels))
        return NotesSnapshot(version: 2, managedLabels: discovered, notes: legacyNotes)
    }
}

// MARK: - Pure Notes Domain Engine (Testable Value Type)

public struct NotesDocument: Equatable, Sendable {
    public var notes: [NoteItem]
    public var managedLabels: [String]

    public init(notes: [NoteItem] = [], managedLabels: [String] = []) {
        self.notes = notes
        self.managedLabels = NoteTagParser.deduplicatedLabels(managedLabels)
    }

    public init(snapshot: NotesSnapshot) {
        self.init(notes: snapshot.notes, managedLabels: snapshot.managedLabels)
    }

    public var snapshot: NotesSnapshot {
        NotesSnapshot(version: 2, managedLabels: managedLabels, notes: notes)
    }

    // MARK: Derived Counts & Collections

    public var activeNotesCount: Int {
        notes.reduce(0) { $0 + ((!$1.isArchived && !$1.isTrashed) ? 1 : 0) }
    }

    public var archivedCount: Int {
        notes.reduce(0) { $0 + (($1.isArchived && !$1.isTrashed) ? 1 : 0) }
    }

    public var trashedCount: Int {
        notes.reduce(0) { $0 + ($1.isTrashed ? 1 : 0) }
    }

    public var floatingNotes: [NoteItem] {
        notes.filter { $0.isFloating && !$0.isTrashed }
    }

    public var allLabels: [String] {
        let nonTrashedLabels = notes.lazy.filter { !$0.isTrashed }.flatMap(\.labels)
        var combined = managedLabels
        combined.append(contentsOf: nonTrashedLabels)
        return NoteTagParser.deduplicatedLabels(combined)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func noteCount(forLabel label: String) -> Int {
        notes.reduce(0) { acc, note in
            guard !note.isTrashed else { return acc }
            let has = note.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
            return acc + (has ? 1 : 0)
        }
    }

    public func noteCount(forColor color: NoteColor) -> Int {
        notes.reduce(0) { acc, note in
            acc + ((!note.isTrashed && note.color == color) ? 1 : 0)
        }
    }

    public func note(id: UUID) -> NoteItem? {
        notes.first { $0.id == id }
    }

    // MARK: CRUD

    @discardableResult
    public mutating func createNote(
        title: String = "",
        body: String = "",
        color: NoteColor = .neutral,
        labels: [String] = [],
        isPinned: Bool = false,
        isFloating: Bool = false,
        now: Date = Date()
    ) -> NoteItem {
        let canonicalLabels = normalizeAndRegisterLabels(labels)
        let item = NoteItem(
            id: UUID(),
            title: title,
            body: body,
            color: color,
            labels: canonicalLabels,
            isPinned: isPinned,
            isFloating: isFloating,
            isArchived: false,
            trashedAt: nil,
            createdAt: now,
            updatedAt: now
        )
        notes.insert(item, at: 0)
        return item
    }

    @discardableResult
    public mutating func duplicateNote(id: UUID, now: Date = Date()) -> NoteItem? {
        guard let original = note(id: id) else { return nil }
        return createNote(
            title: original.title,
            body: original.body,
            color: original.color,
            labels: original.labels,
            isPinned: original.isPinned,
            isFloating: false,
            now: now
        )
    }

    @discardableResult
    public mutating func updateNote(
        _ id: UUID,
        touchUpdatedAt: Bool = true,
        now: Date = Date(),
        mutate: (inout NoteItem) -> Void
    ) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return false }
        var copy = notes[idx]
        mutate(&copy)
        guard copy != notes[idx] else { return false }
        if touchUpdatedAt {
            copy.updatedAt = now
        }
        notes[idx] = copy
        return true
    }

    // MARK: Pin / Float / Color

    @discardableResult
    public mutating func togglePin(id: UUID) -> Bool {
        updateNote(id, touchUpdatedAt: false) { note in
            guard !note.isTrashed else { return }
            note.isPinned.toggle()
            if note.isPinned && note.isArchived {
                note.isArchived = false
            }
        }
    }

    @discardableResult
    public mutating func toggleFloating(id: UUID) -> Bool {
        updateNote(id, touchUpdatedAt: false) { note in
            guard !note.isTrashed else { return }
            note.isFloating.toggle()
            if note.isFloating && note.isArchived {
                note.isArchived = false
            }
        }
    }

    @discardableResult
    public mutating func setFloating(id: UUID, _ floating: Bool) -> Bool {
        updateNote(id, touchUpdatedAt: false) { $0.isFloating = floating }
    }

    @discardableResult
    public mutating func setColor(id: UUID, color: NoteColor) -> Bool {
        updateNote(id, touchUpdatedAt: false) { $0.color = color }
    }

    // MARK: Labels

    @discardableResult
    public mutating func addManagedLabel(_ raw: String) -> (canonical: String, added: Bool)? {
        let norm = NoteTagParser.normalize(raw)
        guard !norm.isEmpty else { return nil }
        if let existing = managedLabels.first(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
            return (existing, false)
        }
        managedLabels.append(norm)
        return (norm, true)
    }

    @discardableResult
    public mutating func renameLabel(from oldName: String, to rawNewName: String) -> Bool {
        let newName = NoteTagParser.normalize(rawNewName)
        guard !newName.isEmpty, oldName != newName else { return false }

        var updatedManaged = NoteTagParser.deduplicatedLabels(
            managedLabels.map { $0.caseInsensitiveCompare(oldName) == .orderedSame ? newName : $0 }
        )
        if !updatedManaged.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame }) {
            updatedManaged.append(newName)
        }
        managedLabels = updatedManaged

        for idx in notes.indices {
            if notes[idx].labels.contains(where: { $0.caseInsensitiveCompare(oldName) == .orderedSame }) {
                notes[idx].labels = NoteTagParser.deduplicatedLabels(
                    notes[idx].labels.map { $0.caseInsensitiveCompare(oldName) == .orderedSame ? newName : $0 }
                )
            }
        }
        return true
    }

    @discardableResult
    public mutating func deleteLabel(_ name: String) -> Bool {
        let beforeManaged = managedLabels.count
        managedLabels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        var changed = (managedLabels.count != beforeManaged)
        for idx in notes.indices {
            let before = notes[idx].labels.count
            notes[idx].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
            if notes[idx].labels.count != before { changed = true }
        }
        return changed
    }

    @discardableResult
    public mutating func toggleLabel(_ rawLabel: String, on noteID: UUID) -> Bool {
        let norm = NoteTagParser.normalize(rawLabel)
        guard !norm.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return false }
        if let existingIdx = notes[idx].labels.firstIndex(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
            notes[idx].labels.remove(at: existingIdx)
        } else {
            let canonical = addManagedLabel(norm)?.canonical ?? norm
            notes[idx].labels.append(canonical)
        }
        return true
    }

    @discardableResult
    public mutating func addLabel(_ rawLabel: String, to noteID: UUID) -> Bool {
        let norm = NoteTagParser.normalize(rawLabel)
        guard !norm.isEmpty, let idx = notes.firstIndex(where: { $0.id == noteID }) else { return false }
        guard !notes[idx].labels.contains(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) else { return false }
        let canonical = addManagedLabel(norm)?.canonical ?? norm
        notes[idx].labels.append(canonical)
        return true
    }

    @discardableResult
    public mutating func removeLabel(_ name: String, from noteID: UUID) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return false }
        let before = notes[idx].labels.count
        notes[idx].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        return notes[idx].labels.count != before
    }

    @discardableResult
    public mutating func syncInlineHashtags(for noteID: UUID) -> Bool {
        guard let note = note(id: noteID) else { return false }
        let detected = NoteTagParser.extractTags(from: note.title + "\n" + note.body)
        var changed = false
        for tag in detected {
            if addLabel(tag, to: noteID) {
                changed = true
            }
        }
        return changed
    }

    private mutating func normalizeAndRegisterLabels(_ rawLabels: [String]) -> [String] {
        var canonical: [String] = []
        for raw in rawLabels {
            if let result = addManagedLabel(raw) {
                canonical.append(result.canonical)
            }
        }
        return NoteTagParser.deduplicatedLabels(canonical)
    }

    // MARK: Archive & Trash Lifecycle

    public mutating func toggleArchive(id: UUID) -> (archiving: Bool, previous: NoteItem)? {
        guard let original = note(id: id), !original.isTrashed else { return nil }
        let archiving = !original.isArchived
        _ = updateNote(id, touchUpdatedAt: false) { note in
            note.isArchived = archiving
            if archiving {
                note.isPinned = false
                note.isFloating = false
            }
        }
        return (archiving, original)
    }

    public mutating func moveToTrash(id: UUID, now: Date = Date()) -> NoteItem? {
        guard let original = note(id: id), !original.isTrashed else { return nil }
        _ = updateNote(id, touchUpdatedAt: false) { note in
            note.trashedAt = now
            note.isPinned = false
            note.isFloating = false
        }
        return original
    }

    @discardableResult
    public mutating func restoreFromTrash(id: UUID) -> Bool {
        guard let original = note(id: id), original.isTrashed else { return false }
        return updateNote(id, touchUpdatedAt: false) { $0.trashedAt = nil }
    }

    @discardableResult
    public mutating func deletePermanently(id: UUID) -> Bool {
        let before = notes.count
        notes.removeAll { $0.id == id }
        return notes.count != before
    }

    @discardableResult
    public mutating func emptyTrash() -> Bool {
        let before = notes.count
        notes.removeAll { $0.isTrashed }
        return notes.count != before
    }

    @discardableResult
    public mutating func clearAll() -> Bool {
        guard !notes.isEmpty || !managedLabels.isEmpty else { return false }
        notes.removeAll()
        managedLabels.removeAll()
        return true
    }

    /// アーカイブやゴミ箱への移動を取り消す。その後に編集した本文やラベルは巻き戻さない。
    public mutating func restoreState(_ snapshot: NoteItem) {
        if let idx = notes.firstIndex(where: { $0.id == snapshot.id }) {
            notes[idx].isPinned = snapshot.isPinned
            notes[idx].isFloating = snapshot.isFloating
            notes[idx].isArchived = snapshot.isArchived
            notes[idx].trashedAt = snapshot.trashedAt
        } else {
            notes.insert(snapshot, at: 0)
        }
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
