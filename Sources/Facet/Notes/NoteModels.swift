import SwiftUI
import Foundation
import Combine
import FacetCore

// MARK: - Refined Google Keep Palette (Light & Dark)

extension NoteColor {
    /// Saturated swatch dot used in color pickers and filter pills.
    var swatchColor: Color {
        switch self {
        case .neutral: return Color(nsColor: .tertiaryLabelColor)
        case .coral:   return Color(red: 0.94, green: 0.45, blue: 0.37)
        case .yellow:  return Color(red: 0.96, green: 0.76, blue: 0.18)
        case .green:   return Color(red: 0.34, green: 0.75, blue: 0.44)
        case .teal:    return Color(red: 0.22, green: 0.73, blue: 0.71)
        case .blue:    return Color(red: 0.35, green: 0.63, blue: 0.96)
        case .purple:  return Color(red: 0.66, green: 0.47, blue: 0.92)
        case .pink:    return Color(red: 0.93, green: 0.45, blue: 0.63)
        }
    }

    func cardBackground(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color(red: 0.125, green: 0.129, blue: 0.141) : Color.white
        case .coral:
            return isDark ? Color(red: 0.310, green: 0.173, blue: 0.165) : Color(red: 0.992, green: 0.910, blue: 0.894)
        case .yellow:
            return isDark ? Color(red: 0.294, green: 0.251, blue: 0.125) : Color(red: 1.000, green: 0.965, blue: 0.812)
        case .green:
            return isDark ? Color(red: 0.149, green: 0.255, blue: 0.180) : Color(red: 0.890, green: 0.965, blue: 0.902)
        case .teal:
            return isDark ? Color(red: 0.125, green: 0.251, blue: 0.263) : Color(red: 0.878, green: 0.965, blue: 0.961)
        case .blue:
            return isDark ? Color(red: 0.145, green: 0.220, blue: 0.314) : Color(red: 0.886, green: 0.941, blue: 0.996)
        case .purple:
            return isDark ? Color(red: 0.227, green: 0.176, blue: 0.314) : Color(red: 0.937, green: 0.906, blue: 0.992)
        case .pink:
            return isDark ? Color(red: 0.298, green: 0.169, blue: 0.227) : Color(red: 0.992, green: 0.902, blue: 0.941)
        }
    }

    func cardBorder(for scheme: ColorScheme, isHovered: Bool = false, isEmphasized: Bool = false) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            if isEmphasized {
                return Color(red: 0.96, green: 0.76, blue: 0.18).opacity(isDark ? 0.72 : 0.75)
            }
            if isHovered {
                return isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.22)
            }
            return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        default:
            let alpha: Double
            if isEmphasized {
                alpha = isDark ? 0.75 : 0.68
            } else if isHovered {
                alpha = isDark ? 0.56 : 0.52
            } else {
                alpha = isDark ? 0.32 : 0.30
            }
            return swatchColor.opacity(alpha)
        }
    }

    static func boardCanvasBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.125, green: 0.129, blue: 0.141) // #202124 Keep Dark
            : Color(red: 0.976, green: 0.978, blue: 0.984)
    }

    static func sidebarActivePill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.255, green: 0.200, blue: 0.110) // #41331C Keep Amber Pill
            : Color(red: 0.996, green: 0.937, blue: 0.765) // #FEEFC3 Keep Light Amber Pill
    }

    static func sidebarActiveText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white
            : Color(red: 0.16, green: 0.13, blue: 0.06)
    }
}

// MARK: - Undo Toast Action

struct NoteUndoToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let restore: () -> Void

    static func == (lhs: NoteUndoToast, rhs: NoteUndoToast) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - NoteStore

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [NoteItem] = []
    @Published private(set) var managedLabels: [String] = []
    @Published var undoToast: NoteUndoToast?

    let storageDirectoryURL: URL
    var storageFileURL: URL { fileURL }
    private let fileURL: URL
    private var saveWorkItem: DispatchWorkItem?
    private var toastDismissWorkItem: DispatchWorkItem?

    init(isStaging: Bool) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(isStaging ? "Facet-Staging" : "Facet", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.storageDirectoryURL = base
        self.fileURL = base.appendingPathComponent("notes.json")
        load()
    }

    // MARK: - Derived Counts & Collections

    var activeNotesCount: Int {
        notes.reduce(0) { $0 + ((!$1.isArchived && !$1.isTrashed) ? 1 : 0) }
    }

    var pinnedCount: Int {
        notes.reduce(0) { $0 + (($1.isPinned && !$1.isArchived && !$1.isTrashed) ? 1 : 0) }
    }

    var archivedCount: Int {
        notes.reduce(0) { $0 + (($1.isArchived && !$1.isTrashed) ? 1 : 0) }
    }

    var trashedCount: Int {
        notes.reduce(0) { $0 + ($1.isTrashed ? 1 : 0) }
    }

    var floatingNotes: [NoteItem] {
        notes.filter { $0.isFloating && !$0.isTrashed }
    }

    /// All known labels (explicitly managed + any present on non-trashed notes), sorted cleanly.
    var allLabels: [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendUnique(_ raw: String) {
            let norm = NoteTagParser.normalize(raw)
            guard !norm.isEmpty else { return }
            let key = norm.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                result.append(norm)
            }
        }

        for lbl in managedLabels { appendUnique(lbl) }
        for note in notes where !note.isTrashed {
            for lbl in note.labels { appendUnique(lbl) }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func noteCount(forLabel label: String) -> Int {
        notes.reduce(0) { acc, note in
            guard !note.isTrashed else { return acc }
            let has = note.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
            return acc + (has ? 1 : 0)
        }
    }

    func noteCount(forColor color: NoteColor) -> Int {
        notes.reduce(0) { acc, note in
            acc + ((!note.isTrashed && note.color == color) ? 1 : 0)
        }
    }

    func partitionedNotes(
        scope: NotesBoardScope = .notes,
        searchText: String = "",
        colorFilter: NoteColor? = nil,
        floatingOnly: Bool = false
    ) -> PartitionedNotes {
        NoteQueryEngine.filterAndPartition(
            notes: notes,
            scope: scope,
            searchText: searchText,
            colorFilter: colorFilter,
            floatingOnly: floatingOnly
        )
    }

    func note(id: UUID) -> NoteItem? {
        notes.first { $0.id == id }
    }

    // MARK: - Note CRUD

    @discardableResult
    func createNote(
        title: String = "",
        body: String = "",
        color: NoteColor = .neutral,
        labels: [String] = [],
        isPinned: Bool = false,
        isFloating: Bool = false
    ) -> NoteItem {
        let now = Date()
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
            labels: original.labels,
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

    // MARK: - Pin / Float / Color

    func togglePin(id: UUID) {
        updateNote(id, touchUpdatedAt: false) { note in
            guard !note.isTrashed else { return }
            note.isPinned.toggle()
            if note.isPinned && note.isArchived {
                note.isArchived = false
            }
        }
    }

    func toggleFloating(id: UUID) {
        updateNote(id, touchUpdatedAt: false) { note in
            guard !note.isTrashed else { return }
            note.isFloating.toggle()
            if note.isFloating && note.isArchived {
                note.isArchived = false
            }
        }
    }

    func setFloating(id: UUID, _ floating: Bool) {
        updateNote(id, touchUpdatedAt: false) { $0.isFloating = floating }
    }

    func setColor(id: UUID, color: NoteColor) {
        updateNote(id, touchUpdatedAt: false) { $0.color = color }
    }

    // MARK: - Labels / Hashtags

    @discardableResult
    func addManagedLabel(_ raw: String) -> String? {
        let norm = NoteTagParser.normalize(raw)
        guard !norm.isEmpty else { return nil }
        if let existing = managedLabels.first(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
            return existing
        }
        managedLabels.append(norm)
        scheduleSave()
        return norm
    }

    func renameLabel(from oldName: String, to rawNewName: String) {
        let newName = NoteTagParser.normalize(rawNewName)
        guard !newName.isEmpty else { return }
        guard oldName != newName else { return }

        // Update managedLabels list
        var updatedManaged: [String] = []
        var seen: Set<String> = []
        for lbl in managedLabels {
            let replaced = lbl.caseInsensitiveCompare(oldName) == .orderedSame ? newName : lbl
            let key = replaced.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                updatedManaged.append(replaced)
            }
        }
        if !seen.contains(newName.lowercased()) {
            updatedManaged.append(newName)
        }
        managedLabels = updatedManaged

        // Update all notes referencing oldName
        for idx in notes.indices {
            if notes[idx].labels.contains(where: { $0.caseInsensitiveCompare(oldName) == .orderedSame }) {
                var next: [String] = []
                var noteSeen: Set<String> = []
                for lbl in notes[idx].labels {
                    let replaced = lbl.caseInsensitiveCompare(oldName) == .orderedSame ? newName : lbl
                    let key = replaced.lowercased()
                    if !noteSeen.contains(key) {
                        noteSeen.insert(key)
                        next.append(replaced)
                    }
                }
                notes[idx].labels = next
            }
        }
        scheduleSave()
    }

    func deleteLabel(_ name: String) {
        managedLabels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        for idx in notes.indices {
            notes[idx].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        scheduleSave()
    }

    func toggleLabel(_ rawLabel: String, on noteID: UUID) {
        let norm = NoteTagParser.normalize(rawLabel)
        guard !norm.isEmpty else { return }
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }

        if let existingIdx = notes[idx].labels.firstIndex(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
            notes[idx].labels.remove(at: existingIdx)
        } else {
            let canonical = addManagedLabel(norm) ?? norm
            notes[idx].labels.append(canonical)
        }
        scheduleSave()
    }

    func addLabel(_ rawLabel: String, to noteID: UUID) {
        let norm = NoteTagParser.normalize(rawLabel)
        guard !norm.isEmpty else { return }
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        guard !notes[idx].labels.contains(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) else { return }
        let canonical = addManagedLabel(norm) ?? norm
        notes[idx].labels.append(canonical)
        scheduleSave()
    }

    func removeLabel(_ name: String, from noteID: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let before = notes[idx].labels.count
        notes[idx].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        if notes[idx].labels.count != before {
            scheduleSave()
        }
    }

    /// Scans `note.title` + `note.body` for `#tag` tokens and attaches any newly typed tags automatically.
    func syncInlineHashtags(for noteID: UUID) {
        guard let note = note(id: noteID) else { return }
        let detected = NoteTagParser.extractTags(from: note.title + "\n" + note.body)
        for tag in detected {
            addLabel(tag, to: noteID)
        }
    }

    private func normalizeAndRegisterLabels(_ rawLabels: [String]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        for raw in rawLabels {
            guard let canonical = addManagedLabel(raw) else { continue }
            let key = canonical.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                out.append(canonical)
            }
        }
        return out
    }

    // MARK: - Archive & Trash Lifecycle (with Undo Toast)

    func toggleArchive(id: UUID) {
        guard let original = note(id: id), !original.isTrashed else { return }
        let archiving = !original.isArchived
        let snapshot = original

        updateNote(id, touchUpdatedAt: false) { note in
            note.isArchived = archiving
            if archiving {
                note.isPinned = false
                note.isFloating = false
            }
        }

        presentUndoToast(
            message: archiving ? "メモをアーカイブしました" : "アーカイブを解除しました"
        ) { [weak self] in
            self?.restoreState(snapshot)
        }
    }

    func moveToTrash(id: UUID) {
        guard let original = note(id: id), !original.isTrashed else { return }
        let snapshot = original

        updateNote(id, touchUpdatedAt: false) { note in
            note.trashedAt = Date()
            note.isPinned = false
            note.isFloating = false
        }

        presentUndoToast(message: "メモをゴミ箱に移動しました") { [weak self] in
            self?.restoreState(snapshot)
        }
    }

    func restoreFromTrash(id: UUID) {
        guard let original = note(id: id), original.isTrashed else { return }
        updateNote(id, touchUpdatedAt: false) { note in
            note.trashedAt = nil
        }
    }

    func deletePermanently(id: UUID) {
        let before = notes.count
        notes.removeAll { $0.id == id }
        if notes.count != before {
            scheduleSave()
        }
    }

    func emptyTrash() {
        let before = notes.count
        notes.removeAll { $0.isTrashed }
        if notes.count != before {
            scheduleSave()
        }
    }

    func clearAll() {
        guard !notes.isEmpty || !managedLabels.isEmpty else { return }
        notes.removeAll()
        managedLabels.removeAll()
        dismissUndoToast()
        scheduleSave()
    }

    private func restoreState(_ snapshot: NoteItem) {
        if let idx = notes.firstIndex(where: { $0.id == snapshot.id }) {
            notes[idx] = snapshot
        } else {
            notes.insert(snapshot, at: 0)
        }
        scheduleSave()
    }

    private func presentUndoToast(message: String, restore: @escaping () -> Void) {
        toastDismissWorkItem?.cancel()
        undoToast = NoteUndoToast(message: message, restore: restore)
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.undoToast = nil
            }
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    func dismissUndoToast() {
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
        undoToast = nil
    }

    // MARK: - Persistence

    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        persistNow()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            notes = []
            managedLabels = []
            return
        }
        if let snapshot = try? NotesSnapshot.decodeFlexible(from: data) {
            notes = snapshot.notes
            managedLabels = snapshot.managedLabels
        } else {
            let backupURL = storageDirectoryURL.appendingPathComponent("notes.corrupted-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            notes = []
            managedLabels = []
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
        let snapshot = NotesSnapshot(version: 2, managedLabels: managedLabels, notes: notes)
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}
