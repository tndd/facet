import SwiftUI
import FacetCore

struct FloatingStickyNoteView: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    let onDockToBoard: () -> Void
    let onOpenBoard: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var localTitle: String = ""
    @State private var localBody: String = ""
    @State private var didLoadInitial: Bool = false
    @State private var isHovered: Bool = false
    @State private var showColorPopover: Bool = false

    private var toolbarVisible: Bool {
        isHovered || showColorPopover
    }

    var body: some View {
        if let note = store.note(id: noteID) {
            VStack(alignment: .leading, spacing: 0) {
                // Header toolbar cleared past top-left close button
                HStack(spacing: 3) {
                    Spacer(minLength: 32)

                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: showColorPopover,
                        activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                        size: 24,
                        iconSize: 11
                    ) {
                        showColorPopover.toggle()
                    }
                    .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                        NoteColorPickerPopover(selectedColor: note.color) { color in
                            store.setColor(id: noteID, color: color)
                            showColorPopover = false
                        }
                    }

                    NoteIconButton(
                        systemName: note.isPinned ? "pin.fill" : "pin",
                        helpText: note.isPinned ? "ピン留めを解除" : "ボード上部にピン留め",
                        isActive: note.isPinned,
                        activeColor: NoteColor.pinAccent,
                        size: 24,
                        iconSize: 11
                    ) {
                        store.togglePin(id: noteID)
                    }

                    NoteIconButton(
                        systemName: "square.grid.2x2",
                        helpText: "メモボードを開く",
                        size: 24,
                        iconSize: 11
                    ) {
                        onOpenBoard()
                    }

                    NoteIconButton(
                        systemName: "arrow.down.right.and.arrow.up.left",
                        helpText: "ボードに戻す",
                        size: 24,
                        iconSize: 10.5
                    ) {
                        onDockToBoard()
                    }
                }
                .opacity(toolbarVisible ? 1.0 : 0.45)
                .padding(.top, 5)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

                TextField("タイトル", text: $localTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .onChange(of: localTitle) { _, newVal in
                        guard didLoadInitial else { return }
                        store.updateNote(noteID) { $0.title = newVal }
                    }

                PlaceholderTextEditor(
                    text: $localBody,
                    placeholder: "メモを入力…",
                    fontSize: 13,
                    lineSpacing: 3.5
                )
                .padding(.horizontal, 10)
                .padding(.bottom, note.labels.isEmpty ? 10 : 4)
                .onChange(of: localBody) { _, newVal in
                    guard didLoadInitial else { return }
                    store.updateNote(noteID) { $0.body = newVal }
                }

                if !note.labels.isEmpty {
                    FlowTagLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(note.labels, id: \.self) { label in
                            NoteLabelChip(name: label, onRemove: {
                                store.removeLabel(label, from: noteID)
                            })
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(note.color.cardBackground(for: colorScheme))
            .onDisappear {
                store.syncInlineHashtags(for: noteID)
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.16)) {
                    isHovered = hovering
                }
            }
            .onAppear {
                if !didLoadInitial {
                    localTitle = note.title
                    localBody = note.body
                    didLoadInitial = true
                }
            }
            .onChange(of: note.title) { _, external in
                if external != localTitle { localTitle = external }
            }
            .onChange(of: note.body) { _, external in
                if external != localBody { localBody = external }
            }
        } else {
            EmptyView()
        }
    }
}
