import Foundation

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
