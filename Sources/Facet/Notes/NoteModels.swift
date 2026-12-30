import SwiftUI
import Foundation
import Combine
import FacetCore

// MARK: - macOS Finder-Aligned Note Palette (Light & Dark)

extension NoteColor {
    /// Shared warm amber accent used for pins, floating badges, and undo highlights.
    static let pinAccent = Color(red: 0.96, green: 0.76, blue: 0.18)

    /// Standard macOS tag swatch color shared across the sidebar, color pickers, and launcher.
    var swatchColor: Color {
        switch self {
        case .neutral: return Color(nsColor: .tertiaryLabelColor)
        case .red:     return Color(nsColor: .systemRed)
        case .orange:  return Color(nsColor: .systemOrange)
        case .yellow:  return Color(nsColor: .systemYellow)
        case .green:   return Color(nsColor: .systemGreen)
        case .blue:    return Color(nsColor: .systemBlue)
        case .purple:  return Color(nsColor: .systemPurple)
        case .gray:    return Color(nsColor: .systemGray)
        }
    }

    func cardBackground(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color(red: 0.125, green: 0.129, blue: 0.141) : Color.white
        case .red:
            return isDark ? Color(red: 0.305, green: 0.155, blue: 0.160) : Color(red: 1.000, green: 0.914, blue: 0.910)
        case .orange:
            return isDark ? Color(red: 0.310, green: 0.205, blue: 0.130) : Color(red: 1.000, green: 0.941, blue: 0.867)
        case .yellow:
            return isDark ? Color(red: 0.294, green: 0.251, blue: 0.125) : Color(red: 1.000, green: 0.970, blue: 0.835)
        case .green:
            return isDark ? Color(red: 0.140, green: 0.255, blue: 0.172) : Color(red: 0.894, green: 0.973, blue: 0.910)
        case .blue:
            return isDark ? Color(red: 0.135, green: 0.215, blue: 0.318) : Color(red: 0.886, green: 0.945, blue: 1.000)
        case .purple:
            return isDark ? Color(red: 0.235, green: 0.165, blue: 0.310) : Color(red: 0.949, green: 0.910, blue: 0.996)
        case .gray:
            return isDark ? Color(red: 0.200, green: 0.204, blue: 0.216) : Color(red: 0.929, green: 0.933, blue: 0.941)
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
        self.archive = NoteArchive(url: fileURL)
        self.storageDirectoryURL = base
        self.fileURL = fileURL
        load()
    }

    // MARK: - Cached Derived Counts & Collections (rebuilt once per mutation, not O(L*N) per keystroke render)

    private(set) var activeNotesCount: Int = 0
    private(set) var archivedCount: Int = 0
    private(set) var trashedCount: Int = 0
    private(set) var floatingNotes: [NoteItem] = []
    private(set) var allLabels: [String] = []
    private var labelCountsCache: [String: Int] = [:]
    private var colorCountsCache: [NoteColor: Int] = [:]

    private func rebuildDerivedCache() {
        activeNotesCount = document.activeNotesCount
        archivedCount = document.archivedCount
        trashedCount = document.trashedCount
        floatingNotes = document.floatingNotes
        let labels = document.allLabels
        allLabels = labels

        var lCounts: [String: Int] = [:]
        var cCounts: [NoteColor: Int] = [:]
        // Match NotesDocument.noteCount(forLabel:/forColor:) and NoteQueryEngine:
        // include archived notes in label & color sidebar counts (only exclude trashed notes).
        for note in document.notes where !note.isTrashed {
            cCounts[note.color, default: 0] += 1
            var seenLower = Set<String>()
            for raw in note.labels {
                let lower = raw.lowercased()
                if seenLower.insert(lower).inserted {
                    lCounts[lower, default: 0] += 1
                }
            }
        }
        labelCountsCache = lCounts
        colorCountsCache = cCounts
    }

    func noteCount(forLabel label: String) -> Int {
        labelCountsCache[label.lowercased()] ?? 0
    }

    func noteCount(forColor color: NoteColor) -> Int {
        colorCountsCache[color] ?? 0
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
        rebuildDerivedCache()
        if notes != document.notes {
            notes = document.notes
        }
        if managedLabels != document.managedLabels {
            managedLabels = document.managedLabels
        }
        scheduleSave()
    }

    private let archive: NoteArchive
    private var revision = 0
    @Published private(set) var readBlocked = false
    var onSaveFailure: (() -> Void)?
    @Published private(set) var saveFailed = false {
        didSet { if saveFailed && !oldValue { onSaveFailure?() } }
    }
    @Published private(set) var recovered = false

    func retry() {
        if readBlocked { load() } else { flush() }
    }

    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard !readBlocked else { return }
        revision &+= 1
        let snapshot = document.snapshot
        let (success, stillRecovered) = ioQueue.sync { () -> (Bool, Bool) in
            let ok = archive.save(snapshot, forceBackup: true)
            return (ok, archive.recovered)
        }
        saveFailed = !success
        if success && !stillRecovered { recovered = false }
    }

    private func load() {
        do {
            let (doc, rec) = try ioQueue.sync { () -> (NotesDocument, Bool) in
                let d = try archive.load()
                return (d, archive.recovered)
            }
            document = doc
            recovered = rec
            rebuildDerivedCache()
            notes = document.notes
            managedLabels = document.managedLabels
            readBlocked = false
        } catch {
            readBlocked = true
        }
    }

    private func scheduleSave() {
        guard !readBlocked else { return }
        revision &+= 1
        let expected = revision
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.document.snapshot
            let archive = self.archive
            self.ioQueue.async {
                let success = archive.save(snapshot, forceBackup: false)
                let recovered = archive.recovered
                DispatchQueue.main.async {
                    guard expected == self.revision else { return }
                    self.saveFailed = !success
                    self.recovered = recovered
                }
            }
        }
        saveWorkItem = work
        // 1.0s typing debounce reduces disk writes during active note editing by 4x while flush() persists immediately on close/sleep/quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}

/// 読み込み後は直列の保存キューだけで操作する。原本が外部で変わった場合も保護する。
private final class NoteArchive: @unchecked Sendable {
    let url: URL
    private var previous: URL { url.appendingPathExtension("previous") }
    private var original: Data?
    private var saved: NotesSnapshot?
    private(set) var recovered = false
    private var lastBackupTime: TimeInterval = 0
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    init(url: URL) { self.url = url }

    func load() throws -> NotesDocument {
        original = try AtomicJSONStore.read(url)
        let document: NotesDocument
        if let original {
            do {
                document = NotesDocument(snapshot: try NotesSnapshot.decodeFlexible(from: original))
            } catch {
                let backup = try Data(contentsOf: previous)
                document = NotesDocument(snapshot: try NotesSnapshot.decodeFlexible(from: backup))
                try original.write(to: url.appendingPathExtension("corrupt-" + UUID().uuidString), options: .atomic)
                recovered = true
            }
        } else {
            document = NotesDocument()
        }
        saved = document.snapshot
        return document
    }

    func save(_ snapshot: NotesSnapshot, forceBackup: Bool = false) -> Bool {
        guard saved != snapshot else { return true }
        do {
            guard try AtomicJSONStore.read(url) == original else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            if let original, !recovered, (forceBackup || lastBackupTime == 0 || (now - lastBackupTime) >= 60.0) {
                try original.write(to: previous, options: .atomic)
                lastBackupTime = now
            }
            let data = try encoder.encode(snapshot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            original = data
            saved = snapshot
            recovered = false
            return true
        } catch {
            return false
        }
    }
}
