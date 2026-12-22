import AppKit
import SwiftUI

// MARK: - Full Google Keep-style Notes Board

struct NotesBoardView: View {
    @ObservedObject var store: NoteStore
    let onOpenQuickNote: () -> Void

    @State private var searchText: String = ""
    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftColor: NoteColor = .yellow
    @State private var isComposerExpanded: Bool = false
    @State private var editingNoteID: UUID?

    @Environment(\.colorScheme) private var colorScheme

    private let columns = [
        GridItem(.adaptive(minimum: 195, maximum: 260), spacing: 12, alignment: .top)
    ]

    private var filteredPinned: [NoteItem] {
        filter(store.pinnedNotes)
    }

    private var filteredOthers: [NoteItem] {
        filter(store.otherNotes)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBar
                composerCard

                if filteredPinned.isEmpty && filteredOthers.isEmpty {
                    emptyState
                } else {
                    if !filteredPinned.isEmpty {
                        sectionHeader("ピン留め")
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(filteredPinned) { note in
                                noteCard(note)
                            }
                        }
                    }

                    if !filteredOthers.isEmpty {
                        if !filteredPinned.isEmpty {
                            sectionHeader("その他")
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(filteredOthers) { note in
                                noteCard(note)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .sheet(
            isPresented: Binding(
                get: { editingNoteID != nil },
                set: { if !$0 { editingNoteID = nil } }
            )
        ) {
            if let id = editingNoteID {
                NoteEditorSheet(noteID: id, store: store) {
                    editingNoteID = nil
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("メモを検索…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button {
                onOpenQuickNote()
            } label: {
                Label("クイック入力", systemImage: "square.and.pencil")
                    .font(.system(size: 12, weight: .medium))
            }
            .controlSize(.small)
        }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isComposerExpanded {
                TextField("タイトル", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
            }

            TextField(isComposerExpanded ? "メモを入力…" : "メモを作成…", text: $draftBody, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(isComposerExpanded ? 3...8 : 1...2)
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.15)) {
                        isComposerExpanded = true
                    }
                }

            if isComposerExpanded || !draftBody.isEmpty || !draftTitle.isEmpty {
                HStack(spacing: 8) {
                    ForEach(NoteColor.allCases) { c in
                        Circle()
                            .fill(c.dotColor)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(draftColor == c ? 0.7 : 0.15), lineWidth: draftColor == c ? 1.5 : 0.5)
                            )
                            .onTapGesture { draftColor = c }
                            .help(c.label)
                    }

                    Spacer()

                    Button("閉じる") {
                        commitDraft(floatAfter: false)
                        withAnimation(.easeOut(duration: 0.15)) {
                            isComposerExpanded = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                    Button("付箋で出す") {
                        commitDraft(floatAfter: true)
                    }
                    .controlSize(.small)
                    .disabled(isDraftEmpty)

                    Button("追加") {
                        commitDraft(floatAfter: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDraftEmpty)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(draftColor.cardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(draftColor.cardBorder(for: colorScheme), lineWidth: 1)
        )
    }

    private func noteCard(_ note: NoteItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                if !note.title.isEmpty {
                    Text(note.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer()
                }

                Button {
                    store.togglePin(id: note.id)
                } label: {
                    Image(systemName: note.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundStyle(note.isPinned ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless)
                .help("ピン留め")
            }

            if !note.body.isEmpty {
                Text(note.body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                ForEach(NoteColor.allCases) { c in
                    Circle()
                        .fill(c.dotColor)
                        .frame(width: 9, height: 9)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(note.color == c ? 0.65 : 0.12), lineWidth: note.color == c ? 1.2 : 0.5)
                        )
                        .onTapGesture {
                            store.setColor(id: note.id, color: c)
                        }
                        .help(c.label)
                }

                Spacer()

                Button {
                    store.toggleFloating(id: note.id)
                } label: {
                    Image(systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus")
                        .font(.system(size: 11))
                        .foregroundStyle(note.isFloating ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless)
                .help(note.isFloating ? "デスクトップ付箋を閉じる" : "デスクトップに付箋として浮かせる")

                Button(role: .destructive) {
                    store.deleteNote(id: note.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("削除")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(note.color.cardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(note.color.cardBorder(for: colorScheme), lineWidth: note.isFloating ? 1.4 : 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            editingNoteID = note.id
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "note.text")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(searchText.isEmpty ? "まだメモがありません" : "一致するメモがありません")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if searchText.isEmpty {
                Text("上の入力欄、またはランチャーから「クイックメモ」で追加できます。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var isDraftEmpty: Bool {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commitDraft(floatAfter: Bool) {
        guard !isDraftEmpty else { return }
        store.createNote(
            title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            body: draftBody.trimmingCharacters(in: .whitespacesAndNewlines),
            color: draftColor,
            isFloating: floatAfter
        )
        draftTitle = ""
        draftBody = ""
    }

    private func filter(_ items: [NoteItem]) -> [NoteItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.title.lowercased().contains(q) || $0.body.lowercased().contains(q)
        }
    }
}

private struct NoteEditorSheet: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let note = store.note(id: noteID) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("メモを編集")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.togglePin(id: noteID)
                    } label: {
                        Image(systemName: note.isPinned ? "pin.fill" : "pin")
                            .foregroundStyle(note.isPinned ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("ピン留め")

                    Button {
                        store.toggleFloating(id: noteID)
                    } label: {
                        Label(
                            note.isFloating ? "ボードに戻す" : "付箋で浮かせる",
                            systemImage: note.isFloating ? "arrow.down.right.and.arrow.up.left" : "macwindow.on.rectangle"
                        )
                        .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }

                TextField(
                    "タイトル",
                    text: Binding(
                        get: { store.note(id: noteID)?.title ?? "" },
                        set: { val in store.updateNote(noteID) { $0.title = val } }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))

                TextEditor(
                    text: Binding(
                        get: { store.note(id: noteID)?.body ?? "" },
                        set: { val in store.updateNote(noteID) { $0.body = val } }
                    )
                )
                .font(.system(size: 13.5))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 160)

                HStack(spacing: 8) {
                    ForEach(NoteColor.allCases) { c in
                        Circle()
                            .fill(c.dotColor)
                            .frame(width: 13, height: 13)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(note.color == c ? 0.7 : 0.15), lineWidth: note.color == c ? 1.5 : 0.5)
                            )
                            .onTapGesture {
                                store.setColor(id: noteID, color: c)
                            }
                    }

                    Spacer()

                    Button("削除", role: .destructive) {
                        store.deleteNote(id: noteID)
                        onClose()
                    }
                    .controlSize(.small)

                    Button("完了") {
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(18)
            .frame(width: 440, height: 320)
            .background(note.color.cardBackground(for: colorScheme))
        }
    }
}

// MARK: - Quick Capture Panel (separate from Launcher so Tab stays reserved for Clipboard)

private final class QuickNotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class QuickNotePanelController: NSObject {
    private let store: NoteStore
    private let onOpenBoard: () -> Void

    private var panel: QuickNotePanel?
    private var keyMonitor: Any?
    private var draft = QuickNoteDraft()

    init(store: NoteStore, onOpenBoard: @escaping () -> Void) {
        self.store = store
        self.onOpenBoard = onOpenBoard
        super.init()
    }

    func show() {
        draft.reset()
        let panel = ensurePanel()
        positionCentered(panel)
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide(saveIfNeeded: Bool) {
        if saveIfNeeded {
            _ = commitDraft(floatAfter: false)
        }
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    @discardableResult
    private func commitDraft(floatAfter: Bool) -> NoteItem? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !body.isEmpty else { return nil }
        let note = store.createNote(
            title: title,
            body: body,
            color: draft.color,
            isFloating: floatAfter
        )
        draft.reset()
        return note
    }

    private func expandToBoard() {
        _ = commitDraft(floatAfter: false)
        removeKeyMonitor()
        panel?.orderOut(nil)
        onOpenBoard()
    }

    private func popOutAsSticky() {
        _ = commitDraft(floatAfter: true)
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> QuickNotePanel {
        if let panel { return panel }
        let panel = QuickNotePanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false

        let view = QuickNoteCaptureView(
            draft: draft,
            onSaveAndClose: { [weak self] in self?.hide(saveIfNeeded: true) },
            onExpandBoard: { [weak self] in self?.expandToBoard() },
            onFloatSticky: { [weak self] in self?.popOutAsSticky() }
        )
        panel.contentView = NSHostingView(rootView: view)
        self.panel = panel
        return panel
    }

    private func positionCentered(_ panel: NSPanel) {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = screen.midX - panel.frame.width / 2
        let y = screen.midY + 90
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, event.window === panel else {
                return event
            }
            if let tv = panel.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53 { // Esc -> save if non-empty & close
                self.hide(saveIfNeeded: true)
                return nil
            }
            if mods == .command {
                switch event.keyCode {
                case 36, 76: // Cmd+Return -> save & close
                    self.hide(saveIfNeeded: true)
                    return nil
                case 11: // Cmd+B -> expand to Board
                    self.expandToBoard()
                    return nil
                case 35: // Cmd+P -> pop out as floating sticky
                    self.popOutAsSticky()
                    return nil
                default:
                    break
                }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

@MainActor
private final class QuickNoteDraft: ObservableObject {
    @Published var title: String = ""
    @Published var body: String = ""
    @Published var color: NoteColor = .yellow

    func reset() {
        title = ""
        body = ""
    }
}

private struct QuickNoteCaptureView: View {
    @ObservedObject var draft: QuickNoteDraft
    let onSaveAndClose: () -> Void
    let onExpandBoard: () -> Void
    let onFloatSticky: () -> Void

    @FocusState private var bodyFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("クイックメモ")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                ForEach(NoteColor.allCases) { c in
                    Circle()
                        .fill(c.dotColor)
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(draft.color == c ? 0.7 : 0.15), lineWidth: draft.color == c ? 1.3 : 0.5)
                        )
                        .onTapGesture { draft.color = c }
                }
            }

            TextField("タイトル（省略可）", text: $draft.title)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))

            TextEditor(text: $draft.body)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .focused($bodyFocused)
                .frame(minHeight: 100)

            HStack(spacing: 8) {
                Button("ボードで開く (⌘B)") {
                    onExpandBoard()
                }
                .controlSize(.small)

                Button("付箋で浮かせる (⌘P)") {
                    onFloatSticky()
                }
                .controlSize(.small)

                Spacer()

                Button("保存 (⌘↩)") {
                    onSaveAndClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 420, height: 220)
        .background(draft.color.cardBackground(for: colorScheme))
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                bodyFocused = true
            }
        }
    }
}
