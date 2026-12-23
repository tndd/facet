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

// MARK: - Note Item

public struct NoteItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String
    public var color: NoteColor
    public var isPinned: Bool
    public var isFloating: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "",
        body: String = "",
        color: NoteColor = .neutral,
        isPinned: Bool = false,
        isFloating: Bool = false,
        createdAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.color = color
        self.isPinned = isPinned
        self.isFloating = isFloating
        self.createdAt = createdAt ?? updatedAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        color = try c.decodeIfPresent(NoteColor.self, forKey: .color) ?? .neutral
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isFloating = try c.decodeIfPresent(Bool.self, forKey: .isFloating) ?? false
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

// MARK: - Single-Pass Filter & Partition Engine

public struct PartitionedNotes: Equatable, Sendable {
    public let pinned: [NoteItem]
    public let others: [NoteItem]

    public var isEmpty: Bool { pinned.isEmpty && others.isEmpty }
    public var totalCount: Int { pinned.count + others.count }

    public init(pinned: [NoteItem], others: [NoteItem]) {
        self.pinned = pinned
        self.others = others
    }
}

public enum NoteQueryEngine {
    /// Filters and partitions notes into pinned and unpinned lists in a single pass,
    /// sorted newest-first by `updatedAt`.
    public static func filterAndPartition(
        notes: [NoteItem],
        searchText: String = "",
        colorFilter: NoteColor? = nil,
        floatingOnly: Bool = false
    ) -> PartitionedNotes {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var pinned: [NoteItem] = []
        var others: [NoteItem] = []
        pinned.reserveCapacity(notes.count / 4 + 1)
        others.reserveCapacity(notes.count)

        for note in notes {
            if floatingOnly && !note.isFloating { continue }
            if let colorFilter, note.color != colorFilter { continue }
            if !query.isEmpty {
                let matchesTitle = note.title.lowercased().contains(query)
                let matchesBody = note.body.lowercased().contains(query)
                if !matchesTitle && !matchesBody { continue }
            }
            if note.isPinned {
                pinned.append(note)
            } else {
                others.append(note)
            }
        }

        let byRecency: (NoteItem, NoteItem) -> Bool = { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.createdAt > rhs.createdAt
        }
        pinned.sort(by: byRecency)
        others.sort(by: byRecency)

        return PartitionedNotes(pinned: pinned, others: others)
    }
}
