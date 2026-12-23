import SwiftUI
import Foundation
import Combine
import FacetCore

// MARK: - Refined Google Keep-Inspired Palette (Light & Dark)

extension NoteColor {
    /// Saturated swatch dot used in color pickers and filter pills.
    var swatchColor: Color {
        switch self {
        case .neutral: return Color(nsColor: .tertiaryLabelColor)
        case .coral:   return Color(red: 0.93, green: 0.44, blue: 0.36)
        case .yellow:  return Color(red: 0.95, green: 0.76, blue: 0.20)
        case .green:   return Color(red: 0.33, green: 0.74, blue: 0.43)
        case .teal:    return Color(red: 0.22, green: 0.72, blue: 0.70)
        case .blue:    return Color(red: 0.34, green: 0.62, blue: 0.96)
        case .purple:  return Color(red: 0.65, green: 0.46, blue: 0.92)
        case .pink:    return Color(red: 0.92, green: 0.44, blue: 0.62)
        }
    }

    func cardBackground(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color(red: 0.165, green: 0.169, blue: 0.184) : Color.white
        case .coral:
            return isDark ? Color(red: 0.255, green: 0.153, blue: 0.145) : Color(red: 0.992, green: 0.914, blue: 0.898)
        case .yellow:
            return isDark ? Color(red: 0.239, green: 0.212, blue: 0.118) : Color(red: 1.000, green: 0.969, blue: 0.824)
        case .green:
            return isDark ? Color(red: 0.133, green: 0.216, blue: 0.157) : Color(red: 0.898, green: 0.965, blue: 0.906)
        case .teal:
            return isDark ? Color(red: 0.118, green: 0.216, blue: 0.224) : Color(red: 0.886, green: 0.965, blue: 0.961)
        case .blue:
            return isDark ? Color(red: 0.129, green: 0.188, blue: 0.263) : Color(red: 0.894, green: 0.945, blue: 0.996)
        case .purple:
            return isDark ? Color(red: 0.192, green: 0.153, blue: 0.263) : Color(red: 0.941, green: 0.914, blue: 0.992)
        case .pink:
            return isDark ? Color(red: 0.247, green: 0.149, blue: 0.196) : Color(red: 0.992, green: 0.910, blue: 0.945)
        }
    }

    func cardBorder(for scheme: ColorScheme, isHovered: Bool = false, isEmphasized: Bool = false) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            if isEmphasized {
                return Color.accentColor.opacity(isDark ? 0.65 : 0.55)
            }
            if isHovered {
                return isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)
            }
            return isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.085)
        default:
            let alpha: Double
            if isEmphasized {
                alpha = isDark ? 0.70 : 0.65
            } else if isHovered {
                alpha = isDark ? 0.52 : 0.50
            } else {
                alpha = isDark ? 0.28 : 0.30
            }
            return swatchColor.opacity(alpha)
        }
    }

    static func boardCanvasBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.118, green: 0.122, blue: 0.133)
            : Color(red: 0.965, green: 0.969, blue: 0.976)
    }

    static func toolbarSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.137, green: 0.141, blue: 0.155)
            : Color(red: 0.985, green: 0.987, blue: 0.992)
    }
}

// MARK: - NoteStore

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [NoteItem] = []

    let storageDirectoryURL: URL
    var storageFileURL: URL { fileURL }
    private let fileURL: URL
    private var saveWorkItem: DispatchWorkItem?

    init(isStaging: Bool) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(isStaging ? "Facet-Staging" : "Facet", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.storageDirectoryURL = base
        self.fileURL = base.appendingPathComponent("notes.json")
        load()
    }

    var pinnedCount: Int {
        notes.reduce(0) { $0 + ($1.isPinned ? 1 : 0) }
    }

    var floatingNotes: [NoteItem] {
        notes.filter(\.isFloating)
    }

    var usedColors: [NoteColor] {
        let present = Set(notes.map(\.color))
        return NoteColor.allCases.filter { present.contains($0) }
    }

    func partitionedNotes(
        searchText: String = "",
        colorFilter: NoteColor? = nil,
        floatingOnly: Bool = false
    ) -> PartitionedNotes {
        NoteQueryEngine.filterAndPartition(
            notes: notes,
            searchText: searchText,
            colorFilter: colorFilter,
            floatingOnly: floatingOnly
        )
    }

    func note(id: UUID) -> NoteItem? {
        notes.first { $0.id == id }
    }

    @discardableResult
    func createNote(
        title: String = "",
        body: String = "",
        color: NoteColor = .neutral,
        isPinned: Bool = false,
        isFloating: Bool = false
    ) -> NoteItem {
        let now = Date()
        let item = NoteItem(
            id: UUID(),
            title: title,
            body: body,
            color: color,
            isPinned: isPinned,
            isFloating: isFloating,
            createdAt: now,
            updatedAt: now
        )
        notes.insert(item, at: 0)
        scheduleSave()
        return item
    }

    @discardableResult
    func duplicateNote(id: UUID) -> NoteItem? {
        guard let original = note(id: id) else { return nil }
        return createNote(
            title: original.title,
            body: original.body,
            color: original.color,
            isPinned: original.isPinned,
            isFloating: false
        )
    }

    func updateNote(_ id: UUID, touchUpdatedAt: Bool = true, mutate: (inout NoteItem) -> Void) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        var copy = notes[idx]
        mutate(&copy)
        guard copy != notes[idx] else { return }
        if touchUpdatedAt {
            copy.updatedAt = Date()
        }
        notes[idx] = copy
        scheduleSave()
    }

    func deleteNote(id: UUID) {
        let before = notes.count
        notes.removeAll { $0.id == id }
        if notes.count != before {
            scheduleSave()
        }
    }

    func clearAll() {
        guard !notes.isEmpty else { return }
        notes.removeAll()
        scheduleSave()
    }

    func togglePin(id: UUID) {
        updateNote(id, touchUpdatedAt: false) { $0.isPinned.toggle() }
    }

    func toggleFloating(id: UUID) {
        updateNote(id, touchUpdatedAt: false) { $0.isFloating.toggle() }
    }

    func setFloating(id: UUID, _ floating: Bool) {
        updateNote(id, touchUpdatedAt: false) { $0.isFloating = floating }
    }

    func setColor(id: UUID, color: NoteColor) {
        updateNote(id, touchUpdatedAt: false) { $0.color = color }
    }

    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        persistNow()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            notes = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([NoteItem].self, from: data) {
            notes = decoded
        } else {
            // Back up unreadable file before starting clean so user data is never silently lost
            let backupURL = storageDirectoryURL.appendingPathComponent("notes.corrupted-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            notes = []
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistNow()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func persistNow() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(notes) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}
