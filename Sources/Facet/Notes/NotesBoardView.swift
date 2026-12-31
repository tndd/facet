import AppKit
import SwiftUI
import FacetCore

// MARK: - Google Keep-Style Notes Board View (2-Pane Sidebar + Masonry Canvas)

struct NotesBoardView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus

    @AppStorage("facet.notes.layoutMode") private var layoutModeRaw: String = NotesBoardLayoutMode.grid.rawValue
    @AppStorage("facet.notes.sidebarVisible") private var isSidebarVisible: Bool = true
    @AppStorage("facet.notes.sidebarLabelsExpanded") private var isLabelsSectionExpanded: Bool = true
    @AppStorage("facet.notes.sidebarColorsExpanded") private var isColorsSectionExpanded: Bool = true

    @State var scope: NotesBoardScope = .notes
    @State var searchText: String = ""
    @State var selectedColorFilter: NoteColor? = nil
    @State var composerFocusTrigger: Int = 0
    @State var composerCommitTrigger: Int = 0

    @State private var scaleFeedback: Int?
    @State var editing = BoardEditing()
    @State private var rootAnchorBox = NoteViewAnchorBox()
    @State private var showLabelsEditorSheet: Bool = false
    @State var showEmptyTrashConfirm: Bool = false

    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) var colorScheme

    var layoutMode: NotesBoardLayoutMode {
        NotesBoardLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

    private var metrics: NoteEditorLayoutMetrics {
        NoteEditorLayoutMetrics(uiScale: commandBus.detailUIScale, bodyFontSizePx: commandBus.bodyFontSizePx)
    }

    var s: CGFloat { metrics.scale }
    var fs: CGFloat { metrics.textScale }

    var canShowComposer: Bool {
        switch scope {
        case .notes, .label, .color: return true
        case .floating, .archive, .trash: return false
        }
    }

    var currentScopeLabel: String? {
        if case .label(let name) = scope { return name }
        return nil
    }

    var hasActiveSearchOrColorFilter: Bool {
        selectedColorFilter != nil || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let partitioned = store.partitionedNotes(
            scope: scope,
            searchText: searchText,
            colorFilter: selectedColorFilter
        )

        ZStack(alignment: .topLeading) {
            ZStack(alignment: .bottomLeading) {
                VStack(spacing: 0) {
                    if store.readBlocked || store.saveFailed || store.recovered {
                        HStack {
                            Text(store.readBlocked ? "メモを読み込めません。原本を保護中です。" :
                                (store.saveFailed ? "メモを保存できません。変更は未保存です。" : "前回の保存内容から復旧しました。"))
                            Spacer()
                            if store.readBlocked || store.saveFailed {
                                Button("再試行") { store.retry() }
                            }
                        }
                        .padding(10)
                        .background(.orange.opacity(0.15))
                    }
                    NotesBoardTopBar(
                        scope: scope,
                        isSidebarVisible: $isSidebarVisible,
                        searchText: $searchText,
                        selectedColorFilter: $selectedColorFilter,
                        layoutModeRaw: $layoutModeRaw,
                        searchFocused: $isSearchFocused
                    )
                    .disabled(store.readBlocked)
                    Divider().opacity(colorScheme == .dark ? 0.28 : 0.55)

                    HStack(spacing: 0) {
                        if isSidebarVisible {
                            NotesBoardSidebar(
                                store: store,
                                scope: scope,
                                isLabelsSectionExpanded: $isLabelsSectionExpanded,
                                isColorsSectionExpanded: $isColorsSectionExpanded,
                                onSelectScope: selectScope,
                                onOpenLabelsEditor: { showLabelsEditorSheet = true }
                            )
                            .transition(.move(edge: .leading).combined(with: .opacity))
                        }

                        boardCanvas(partitioned: partitioned)
                    }
                    .disabled(store.readBlocked)
                }
                .background(NoteColor.boardCanvasBackground(for: colorScheme))

                if let toast = store.undoToast {
                    undoToastBanner(toast)
                        .padding(.leading, isSidebarVisible ? nscaled(224, by: s) + nscaled(20, by: s) : nscaled(24, by: s))
                        .padding(.bottom, nscaled(20, by: s))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let session = editing.session, let note = store.note(id: session.noteID) {
                NoteEditorZoomOverlayView(
                    note: note,
                    sourceFrame: session.sourceFrame,
                    cardAnchor: session.anchor,
                    rootAnchor: rootAnchorBox,
                    store: store,
                    commandBus: commandBus,
                    onJumpToLabel: { label in
                        scope = .label(label)
                    },
                    onDismissComplete: {
                        editing.close()
                    }
                )
                .id(session.noteID)
                .zIndex(100)
            }
        }
        .overlay(alignment: .bottom) {
            if let percent = scaleFeedback {
                Text("\(percent)%")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .padding(.bottom, 26)
                    .allowsHitTesting(false)
                    .task(id: percent) {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        withAnimation(.easeOut(duration: 0.15)) { scaleFeedback = nil }
                    }
            }
        }
        .onChange(of: commandBus.detailUIScale) { _, scale in
            scaleFeedback = BoardZoom.percent(scale)
        }
        .background(NoteViewAnchorReporter(box: rootAnchorBox, isFlippedRoot: true))
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.notesUIScale, s)
        .environment(\.notesFontScale, fs)
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isSidebarVisible)
        .animation(.spring(response: 0.25, dampingFraction: 0.88), value: store.undoToast)
        .onAppear {
            commandBus.onEscape = {
                handleEscape()
            }
        }
        .onDisappear { commandBus.onEscape = nil }
        .onChange(of: store.notes) { _, _ in
            if let session = editing.session, store.note(id: session.noteID) == nil {
                editing.close()
            }
        }
        .onChange(of: scope) { _, newScope in
            if case .color = newScope {
                selectedColorFilter = nil
            }
        }
        .onChange(of: commandBus.focusSearchTrigger) { _, _ in
            guard editing.session == nil else { return }
            isSearchFocused = true
        }
        .onChange(of: commandBus.focusComposerTrigger) { _, _ in
            guard editing.session == nil else { return }
            if !canShowComposer {
                scope = .notes
            }
            composerFocusTrigger &+= 1
        }
        .onChange(of: commandBus.toggleSidebarTrigger) { _, _ in
            guard editing.session == nil else { return }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                isSidebarVisible.toggle()
            }
        }
        .sheet(isPresented: $showLabelsEditorSheet) {
            NoteLabelsEditorSheet(store: store) { deletedLabel in
                if case .label(let active) = scope,
                   active.caseInsensitiveCompare(deletedLabel) == .orderedSame {
                    scope = .notes
                }
            } onRenamed: { oldName, newName in
                if case .label(let active) = scope,
                   active.caseInsensitiveCompare(oldName) == .orderedSame {
                    scope = .label(newName)
                }
            }
        }
        .confirmationDialog(
            "ゴミ箱を空にしますか？",
            isPresented: $showEmptyTrashConfirm,
            titleVisibility: .visible
        ) {
            Button("ゴミ箱を空にする", role: .destructive) {
                store.emptyTrash()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("ゴミ箱内のすべてのメモが完全に削除され、元に戻せません。")
        }
    }

    private func selectScope(_ next: NotesBoardScope) {
        composerCommitTrigger &+= 1
        scope = next
    }

    private func handleEscape() -> Bool {
        if editing.session != nil {
            if let closeOverlay = commandBus.onRequestCloseEditor {
                closeOverlay()
            } else {
                editing.close()
            }
            return true
        }
        if showLabelsEditorSheet {
            showLabelsEditorSheet = false
            return true
        }
        if commandBus.isComposerExpanded {
            composerCommitTrigger &+= 1
            return true
        }
        if isSearchFocused {
            isSearchFocused = false
            return true
        }
        commandBus.requestCloseWindow()
        return true
    }

    func openNoteEditor(note: NoteItem, anchor: NoteViewAnchorBox) {
        guard !note.isTrashed else { return }
        composerCommitTrigger &+= 1
        isSearchFocused = false
        editing.open(note, anchor: anchor, root: rootAnchorBox)
    }
}
