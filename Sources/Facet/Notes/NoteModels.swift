import SwiftUI
import Foundation
import Combine

enum NoteColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case neutral
    case yellow
    case green
    case blue
    case pink
    case purple

    var id: String { rawValue }

    var label: String {
        switch self {
        case .neutral: return "標準"
        case .yellow:  return "イエロー"
        case .green:   return "グリーン"
        case .blue:    return "ブルー"
        case .pink:    return "ピンク"
        case .purple:  return "パープル"
        }
    }

    var dotColor: Color {
        switch self {
        case .neutral: return Color(nsColor: .tertiaryLabelColor)
        case .yellow:  return Color(red: 0.96, green: 0.78, blue: 0.24)
        case .green:   return Color(red: 0.34, green: 0.76, blue: 0.44)
        case .blue:    return Color(red: 0.35, green: 0.64, blue: 0.96)
        case .pink:    return Color(red: 0.94, green: 0.45, blue: 0.60)
        case .purple:  return Color(red: 0.68, green: 0.48, blue: 0.92)
        }
    }

    func cardBackground(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color(white: 0.16) : Color.white
        case .yellow:
            return isDark ? Color(red: 0.28, green: 0.24, blue: 0.11) : Color(red: 1.00, green: 0.97, blue: 0.80)
        case .green:
            return isDark ? Color(red: 0.12, green: 0.24, blue: 0.16) : Color(red: 0.88, green: 0.97, blue: 0.90)
        case .blue:
            return isDark ? Color(red: 0.12, green: 0.20, blue: 0.30) : Color(red: 0.87, green: 0.94, blue: 1.00)
        case .pink:
            return isDark ? Color(red: 0.29, green: 0.14, blue: 0.20) : Color(red: 1.00, green: 0.90, blue: 0.93)
        case .purple:
            return isDark ? Color(red: 0.22, green: 0.15, blue: 0.30) : Color(red: 0.94, green: 0.90, blue: 1.00)
        }
    }

    func cardBorder(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
        default:
            return dotColor.opacity(isDark ? 0.38 : 0.42)
        }
    }
}

struct NoteItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String = ""
    var body: String = ""
    var color: NoteColor = .neutral
    var isPinned: Bool = false
    var isFloating: Bool = false
    var updatedAt: Date = Date()

    var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [NoteItem] = []

    let storageDirectoryURL: URL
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

    var sortedNotes: [NoteItem] {
        notes.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var pinnedNotes: [NoteItem] {
        sortedNotes.filter(\.isPinned)
    }

    var otherNotes: [NoteItem] {
        sortedNotes.filter { !$0.isPinned }
    }

    var floatingNotes: [NoteItem] {
        notes.filter(\.isFloating)
    }

    func note(id: UUID) -> NoteItem? {
        notes.first { $0.id == id }
    }

    @discardableResult
    func createNote(
        title: String = "",
        body: String = "",
        color: NoteColor = .yellow,
        isPinned: Bool = false,
        isFloating: Bool = false
    ) -> NoteItem {
        let item = NoteItem(
            id: UUID(),
            title: title,
            body: body,
            color: color,
            isPinned: isPinned,
            isFloating: isFloating,
            updatedAt: Date()
        )
        notes.insert(item, at: 0)
        scheduleSave()
        return item
    }

    func updateNote(_ id: UUID, mutate: (inout NoteItem) -> Void) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        mutate(&notes[idx])
        notes[idx].updatedAt = Date()
        scheduleSave()
    }

    func deleteNote(id: UUID) {
        notes.removeAll { $0.id == id }
        scheduleSave()
    }

    func clearAll() {
        notes.removeAll()
        scheduleSave()
    }

    func togglePin(id: UUID) {
        updateNote(id) { $0.isPinned.toggle() }
    }

    func toggleFloating(id: UUID) {
        updateNote(id) { $0.isFloating.toggle() }
    }

    func setFloating(id: UUID, _ floating: Bool) {
        guard let idx = notes.firstIndex(where: { $0.id == id }), notes[idx].isFloating != floating else { return }
        notes[idx].isFloating = floating
        scheduleSave()
    }

    func setColor(id: UUID, color: NoteColor) {
        updateNote(id) { $0.color = color }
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
