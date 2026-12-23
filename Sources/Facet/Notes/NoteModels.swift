import SwiftUI
import Foundation
import Combine
import FacetCore

// MARK: - Refined Google Keep Palette (Light & Dark)

extension NoteColor {
    /// Shared warm amber accent used for pins, floating badges, and undo highlights.
    static let pinAccent = Color(red: 0.96, green: 0.76, blue: 0.18)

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
                return Self.pinAccent.opacity(isDark ? 0.72 : 0.75)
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

// MARK: - NoteStore (Thin @MainActor Reactive Shell over FacetCore.NotesDocument)

@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [NoteItem] = []
    @Published private(set) var managedLabels: [String] = []
    @Published var undoToast: NoteUndoToast?

    private var document = NotesDocument()
    private let ioQueue = DispatchQueue(label: "facet.notes.persistence", qos: .utility)

    let storageDirectoryURL: URL
    var storageFileURL: URL { fileURL }
    private let fileURL: URL
    private var saveWorkItem: DispatchWorkItem?
    private var toastDismissWorkItem: DispatchWorkItem?

    init(fileURL: URL) {
        let base = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.storageDirectoryURL = base
        self.fileURL = fileURL
        load()
    }

    // MARK: - Derived Counts & Collections

    var activeNotesCount: Int { document.activeNotesCount }
    var archivedCount: Int { document.archivedCount }
    var trashedCount: Int { document.trashedCount }
    var floatingNotes: [NoteItem] { document.floatingNotes }
    var allLabels: [String] { document.allLabels }

    func noteCount(forLabel label: String) -> Int {
        document.noteCount(forLabel: label)
    }

    func noteCount(forColor color: NoteColor) -> Int {
        document.noteCount(forColor: color)
    }

    func partitionedNotes(
        scope: NotesBoardScope = .notes,
        searchText: String = "",
        colorFilter: NoteColor? = nil,
        floatingOnly: Bool = false
    ) -> PartitionedNotes {
        NoteQueryEngine.filterAndPartition(
            notes: document.notes,
            scope: scope,
            searchText: searchText,
            colorFilter: colorFilter,
            floatingOnly: floatingOnly
        )
    }

    func note(id: UUID) -> NoteItem? {
        document.note(id: id)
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
        let item = document.createNote(
            title: title,
            body: body,
            color: color,
            labels: labels,
            isPinned: isPinned,
            isFloating: isFloating
        )
        publishAndScheduleSave()
        return item
    }

    @discardableResult
    func duplicateNote(id: UUID) -> NoteItem? {
        guard let copy = document.duplicateNote(id: id) else { return nil }
        publishAndScheduleSave()
        return copy
    }

    func updateNote(_ id: UUID, touchUpdatedAt: Bool = true, mutate: (inout NoteItem) -> Void) {
        if document.updateNote(id, touchUpdatedAt: touchUpdatedAt, mutate: mutate) {
            publishAndScheduleSave()
        }
    }

    // MARK: - Pin / Float / Color

    func togglePin(id: UUID) {
        if document.togglePin(id: id) {
            publishAndScheduleSave()
        }
    }

    func toggleFloating(id: UUID) {
        if document.toggleFloating(id: id) {
            publishAndScheduleSave()
        }
    }

    func setFloating(id: UUID, _ floating: Bool) {
        if document.setFloating(id: id, floating) {
            publishAndScheduleSave()
        }
    }

    func setColor(id: UUID, color: NoteColor) {
        if document.setColor(id: id, color: color) {
            publishAndScheduleSave()
        }
    }

    // MARK: - Labels / Hashtags

    @discardableResult
    func addManagedLabel(_ raw: String) -> String? {
        guard let result = document.addManagedLabel(raw) else { return nil }
        if result.added {
            publishAndScheduleSave()
        }
        return result.canonical
    }

    func renameLabel(from oldName: String, to rawNewName: String) {
        if document.renameLabel(from: oldName, to: rawNewName) {
            publishAndScheduleSave()
        }
    }

    func deleteLabel(_ name: String) {
        if document.deleteLabel(name) {
            publishAndScheduleSave()
        }
    }

    func toggleLabel(_ rawLabel: String, on noteID: UUID) {
        if document.toggleLabel(rawLabel, on: noteID) {
            publishAndScheduleSave()
        }
    }

    func addLabel(_ rawLabel: String, to noteID: UUID) {
        if document.addLabel(rawLabel, to: noteID) {
            publishAndScheduleSave()
        }
    }

    func removeLabel(_ name: String, from noteID: UUID) {
        if document.removeLabel(name, from: noteID) {
            publishAndScheduleSave()
        }
    }

    func syncInlineHashtags(for noteID: UUID) {
        if document.syncInlineHashtags(for: noteID) {
            publishAndScheduleSave()
        }
    }

    // MARK: - Archive & Trash Lifecycle (with Undo Toast)

    func toggleArchive(id: UUID) {
        guard let outcome = document.toggleArchive(id: id) else { return }
        publishAndScheduleSave()
        let snapshot = outcome.previous
        presentUndoToast(
            message: outcome.archiving ? "メモをアーカイブしました" : "アーカイブを解除しました"
        ) { [weak self] in
            self?.restoreState(snapshot)
        }
    }

    func moveToTrash(id: UUID) {
        guard let snapshot = document.moveToTrash(id: id) else { return }
        publishAndScheduleSave()
        presentUndoToast(message: "メモをゴミ箱に移動しました") { [weak self] in
            self?.restoreState(snapshot)
        }
    }

    func restoreFromTrash(id: UUID) {
        if document.restoreFromTrash(id: id) {
            publishAndScheduleSave()
        }
    }

    func deletePermanently(id: UUID) {
        if document.deletePermanently(id: id) {
            publishAndScheduleSave()
        }
    }

    func emptyTrash() {
        if document.emptyTrash() {
            publishAndScheduleSave()
        }
    }

    func clearAll() {
        if document.clearAll() {
            dismissUndoToast()
            publishAndScheduleSave()
        }
    }

    private func restoreState(_ snapshot: NoteItem) {
        document.restoreState(snapshot)
        publishAndScheduleSave()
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

    // MARK: - Persistence (Off-Main-Thread Atomic Writes)

    private func publishAndScheduleSave() {
        if notes != document.notes {
            notes = document.notes
        }
        if managedLabels != document.managedLabels {
            managedLabels = document.managedLabels
        }
        scheduleSave()
    }

    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let snapshot = document.snapshot
        let targetURL = fileURL
        ioQueue.sync {
            Self.writeSnapshot(snapshot, to: targetURL)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            document = NotesDocument()
            notes = []
            managedLabels = []
            return
        }
        if let snapshot = try? NotesSnapshot.decodeFlexible(from: data) {
            document = NotesDocument(snapshot: snapshot)
            notes = document.notes
            managedLabels = document.managedLabels
        } else {
            let backupURL = storageDirectoryURL.appendingPathComponent("notes.corrupted-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            document = NotesDocument()
            notes = []
            managedLabels = []
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.document.snapshot
            let targetURL = self.fileURL
            self.ioQueue.async {
                Self.writeSnapshot(snapshot, to: targetURL)
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private nonisolated static func writeSnapshot(_ snapshot: NotesSnapshot, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}
