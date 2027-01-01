import Combine
import FacetCore
import Foundation
import SwiftUI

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
    /// 保存先がほかで書き換えられ、どちらの内容を使うか選ぶまで保存を止めている。
    @Published private(set) var conflict: NoteConflict?
    /// 競合を解消したとき、選ばれなかった内容を残したファイル。
    @Published private(set) var setAsideFile: URL?

    func retry() {
        if readBlocked { load() } else { flush() }
    }

    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard !readBlocked else { return }
        revision &+= 1
        let snapshot = document.snapshot
        let (result, stillRecovered) = ioQueue.sync {
            (archive.save(snapshot, forceBackup: true), archive.recovered)
        }
        apply(result)
        if result == .saved && !stillRecovered { recovered = false }
    }

    private func apply(_ result: NoteSaveResult) {
        if case .conflict(let found) = result { conflict = found } else { conflict = nil }
        saveFailed = result != .saved
    }

    /// 競合したファイルを別名で残し、この画面の内容で保存する。
    func resolveConflictKeepingCurrent() {
        resolveConflict { archive, snapshot in
            (nil, try archive.overwriteExternal(with: snapshot))
        }
    }

    /// この画面の内容を別名で残し、書き換えられた内容を読み込む。
    func resolveConflictAdoptingExternal() {
        resolveConflict { archive, snapshot in
            let adopted = try archive.adoptExternal(settingAside: snapshot)
            return (adopted.document, adopted.aside)
        }
    }

    func dismissSetAsideFile() { setAsideFile = nil }

    private func resolveConflict(_ resolve: (NoteArchive, NotesSnapshot) throws -> (NotesDocument?, URL?)) {
        guard conflict != nil else { return }
        saveWorkItem?.cancel()
        saveWorkItem = nil
        revision &+= 1
        let snapshot = document.snapshot
        do {
            let (adopted, aside) = try ioQueue.sync { try resolve(archive, snapshot) }
            if let adopted {
                // 読み込む前の状態へ戻す操作は、読み込んだ内容には当てはまらない。
                dismissUndoToast()
                replaceDocument(adopted)
            }
            apply(.saved)
            recovered = false
            setAsideFile = aside
        } catch {
            // 選ぶ間にまた変わった場合などは、いまの状態を確かめ直す。
            flush()
        }
    }

    private func replaceDocument(_ next: NotesDocument) {
        document = next
        rebuildDerivedCache()
        notes = document.notes
        managedLabels = document.managedLabels
    }

    private func load() {
        do {
            let (doc, rec) = try ioQueue.sync { () -> (NotesDocument, Bool) in
                let d = try archive.load()
                return (d, archive.recovered)
            }
            replaceDocument(doc)
            recovered = rec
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
                let result = archive.save(snapshot, forceBackup: false)
                let recovered = archive.recovered
                DispatchQueue.main.async {
                    guard expected == self.revision else { return }
                    self.apply(result)
                    self.recovered = recovered
                }
            }
        }
        saveWorkItem = work
        // 1.0s typing debounce reduces disk writes during active note editing by 4x while flush() persists immediately on close/sleep/quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}
