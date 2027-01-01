import Foundation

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
        let typed = NoteTagParser.normalize(rawNewName)
        // 別のラベルへまとめるときは、そのラベルの表記に合わせる。
        let newName = allLabels.first {
            $0.caseInsensitiveCompare(typed) == .orderedSame && $0.caseInsensitiveCompare(oldName) != .orderedSame
        } ?? typed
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
