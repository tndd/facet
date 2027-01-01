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
