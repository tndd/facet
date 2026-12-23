import SwiftUI
import FacetCore

// MARK: - Spacious Google Keep-Style Modal Note Editor

struct NoteEditorSheet: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    let onJumpToLabel: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var localTitle: String = ""
    @State private var localBody: String = ""
    @State private var didLoadInitial: Bool = false
    @State private var showColorPopover: Bool = false
    @State private var showLabelPopover: Bool = false
    @State private var justCopied: Bool = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if let note = store.note(id: noteID), !note.isTrashed {
                VStack(alignment: .leading, spacing: 0) {
                    // Header: Borderless title + pin/float toggles
                    HStack(alignment: .top, spacing: 10) {
                        TextField("タイトル", text: $localTitle, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 18, weight: .bold))
                            .lineLimit(1...3)
                            .focused($titleFocused)
                            .onChange(of: localTitle) { _, newVal in
                                guard didLoadInitial else { return }
                                store.updateNote(noteID) { $0.title = newVal }
                            }

                        HStack(spacing: 4) {
                            NoteIconButton(
                                systemName: note.isPinned ? "pin.fill" : "pin",
                                helpText: note.isPinned ? "ピン留めを解除" : "ピン留め",
                                isActive: note.isPinned,
                                activeColor: NoteColor.pinAccent,
                                size: 28,
                                iconSize: 13
                            ) {
                                store.togglePin(id: noteID)
                            }

                            NoteIconButton(
                                systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                                helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                                isActive: note.isFloating,
                                activeColor: NoteColor.pinAccent,
                                size: 28,
                                iconSize: 13
                            ) {
                                store.toggleFloating(id: noteID)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 20)
                    .padding(.bottom, 10)

                    // Main editor area with placeholder
                    PlaceholderTextEditor(
                        text: $localBody,
                        placeholder: "メモを入力…（#タグ でラベル追加）",
                        fontSize: 14,
                        lineSpacing: 4.5
                    )
                    .onChange(of: localBody) { _, newVal in
                        guard didLoadInitial else { return }
                        store.updateNote(noteID) { $0.body = newVal }
                    }
                    .padding(.horizontal, 17)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Live `#tag` autocomplete strip while typing `#...`
                    if let prefix = NoteTagParser.trailingTagPrefix(in: localBody) {
                        InlineHashtagSuggestionStrip(
                            prefix: prefix,
                            existingLabels: store.allLabels
                        ) { chosen in
                            localBody = NoteTagParser.strippingTrailingTagPrefix(from: localBody)
                            store.addLabel(chosen, to: noteID)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }

                    // Label chips inside editor
                    if !note.labels.isEmpty {
                        FlowTagLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                            ForEach(note.labels, id: \.self) { label in
                                NoteLabelChip(
                                    name: label,
                                    onTap: { onJumpToLabel(label) },
                                    onRemove: { store.removeLabel(label, from: noteID) }
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                    }

                    Divider()
                        .opacity(colorScheme == .dark ? 0.25 : 0.45)

                    // Bottom action bar
                    HStack(spacing: 4) {
                        NoteIconButton(
                            systemName: "paintpalette",
                            helpText: "背景色を変更",
                            isActive: showColorPopover || note.color != .neutral,
                            activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                            size: 28,
                            iconSize: 13
                        ) {
                            showColorPopover.toggle()
                        }
                        .popover(isPresented: $showColorPopover, arrowEdge: .top) {
                            NoteColorPickerPopover(selectedColor: note.color) { color in
                                store.setColor(id: noteID, color: color)
                                showColorPopover = false
                            }
                        }

                        NoteIconButton(
                            systemName: "tag",
                            helpText: "ラベルを追加・編集",
                            isActive: showLabelPopover || !note.labels.isEmpty,
                            size: 28,
                            iconSize: 12.5
                        ) {
                            showLabelPopover.toggle()
                        }
                        .popover(isPresented: $showLabelPopover, arrowEdge: .top) {
                            NoteLabelPickerPopover(
                                availableLabels: store.allLabels,
                                selectedLabels: note.labels,
                                onToggle: { label in store.toggleLabel(label, on: noteID) },
                                onCreateAndAdd: { newLabel in store.addLabel(newLabel, to: noteID) }
                            )
                        }

                        NoteIconButton(
                            systemName: note.isArchived ? "tray.and.arrow.up" : "archivebox",
                            helpText: note.isArchived ? "アーカイブを解除" : "アーカイブ",
                            size: 28,
                            iconSize: 12.5
                        ) {
                            store.toggleArchive(id: noteID)
                            finishAndClose()
                        }

                        NoteIconButton(
                            systemName: justCopied ? "checkmark" : "doc.on.doc",
                            helpText: "テキストをコピー",
                            isActive: justCopied,
                            activeColor: .green,
                            size: 28,
                            iconSize: 12.5
                        ) {
                            NoteClipboard.copy(note)
                            withAnimation(.easeOut(duration: 0.15)) { justCopied = true }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                withAnimation(.easeOut(duration: 0.2)) { justCopied = false }
                            }
                        }

                        NoteIconButton(
                            systemName: "trash",
                            helpText: "ゴミ箱に移動",
                            isDestructive: true,
                            size: 28,
                            iconSize: 12.5
                        ) {
                            store.moveToTrash(id: noteID)
                            onClose()
                        }

                        Spacer()

                        Text(NoteTimestampFormatter.editorLabel(for: note.updatedAt))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.trailing, 8)

                        Button("完了") {
                            finishAndClose()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .frame(width: 580, height: 460)
                .background(note.color.cardBackground(for: colorScheme))
                .onAppear {
                    if !didLoadInitial {
                        localTitle = note.title
                        localBody = note.body
                        didLoadInitial = true
                    }
                }
                .onDisappear {
                    store.syncInlineHashtags(for: noteID)
                }
                .onChange(of: note.title) { _, external in
                    if external != localTitle { localTitle = external }
                }
                .onChange(of: note.body) { _, external in
                    if external != localBody { localBody = external }
                }
                .background {
                    Button("") { finishAndClose() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                }
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear { onClose() }
            }
        }
    }

    private func finishAndClose() {
        store.syncInlineHashtags(for: noteID)
        onClose()
    }
}
