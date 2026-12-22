import AppKit
import SwiftUI

// MARK: - Full Google Keep-style Notes Board

struct NotesBoardView: View {
    @ObservedObject var store: NoteStore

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
                Text("上の入力欄、またはランチャーで「n {本文}」と入力して追加できます。")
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

// MARK: - Settings Pane (settings only — board lives in its own independent window)

struct NotesSettingsPane: View {
    @ObservedObject var store: NoteStore
    let onOpenBoard: () -> Void

    @State private var showClearConfirm = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.yellow.opacity(0.18))
                            .frame(width: 34, height: 34)
                        Image(systemName: "note.text")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: 0.92, green: 0.68, blue: 0.10))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("独立メモボード（Keep 風）")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("保存済み：\(store.notes.count) 件 · デスクトップ付箋：\(store.floatingNotes.count) 件")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("ボードを開く") {
                        onOpenBoard()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.vertical, 3)
            } header: {
                Text("メモボード")
            } footer: {
                Text("メモボードは設定画面から独立したウィンドウとして開きます。ランチャーから「note」と入力しても開けます。")
            }

            Section {
                LabeledContent("一口メモ") {
                    Text("ランチャーで `n {本文}`")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("保存して閉じる") {
                    Text("Return (↩)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("メモ内で改行") {
                    Text("⌘ Return (⌘↩)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("ボードを開く") {
                    Text("ランチャーで `note`")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("操作方法")
            } footer: {
                Text("一口メモモードではアイコンと枠線が黄色に切り替わり、入力内容が折り返されて縦方向に広がります。保存時に付箋やボードは開きません。")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("保存フォルダを開く")
                            .font(.system(size: 13))
                        Text(store.storageDirectoryURL.appendingPathComponent("notes.json").path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Finder で表示") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            store.storageDirectoryURL.appendingPathComponent("notes.json")
                        ])
                    }
                    .controlSize(.small)
                }

                HStack {
                    Text("すべてのメモを消去")
                        .font(.system(size: 13))
                    Spacer()
                    Button("消去…", role: .destructive) {
                        showClearConfirm = true
                    }
                    .controlSize(.small)
                    .disabled(store.notes.isEmpty)
                }
            } header: {
                Text("データ管理")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "すべてのメモを消去しますか？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("すべて消去", role: .destructive) {
                store.clearAll()
            }
            Button("キャンセル", role: .cancel) {}
        }
    }
}
