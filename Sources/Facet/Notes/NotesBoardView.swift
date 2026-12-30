import AppKit
import SwiftUI
import FacetCore

// MARK: - Board Layout & Command Bridge

enum NotesBoardLayoutMode: String {
    case grid
    case list
}

@MainActor
final class NotesBoardCommandBus: ObservableObject {
    @Published var focusSearchTrigger: Int = 0
    @Published var focusComposerTrigger: Int = 0
    @Published var toggleSidebarTrigger: Int = 0
    @Published var detailUIScale: Double = NotesConfig.defaultDetailUIScale
    @Published var bodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx
    @Published var quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes

    /// Non-published state so toggling composer expansion never animates or re-renders the whole board.
    var isComposerExpanded: Bool = false

    var onOpenSettings: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    var onEscape: (() -> Bool)?
    /// Direct non-published trigger to close an open note editor overlay without re-rendering the board.
    var onRequestCloseEditor: (() -> Void)?

    func requestFocusSearch() {
        focusSearchTrigger &+= 1
    }

    func requestFocusComposer() {
        focusComposerTrigger &+= 1
    }

    func requestToggleSidebar() {
        toggleSidebarTrigger &+= 1
    }

    func requestOpenSettings() {
        onOpenSettings?()
    }

    func requestCloseWindow() {
        onCloseWindow?()
    }
}

// MARK: - Google Keep-Style Notes Board View (2-Pane Sidebar + Masonry Canvas)

struct NotesBoardView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus

    @AppStorage("facet.notes.layoutMode") private var layoutModeRaw: String = NotesBoardLayoutMode.grid.rawValue
    @AppStorage("facet.notes.sidebarVisible") private var isSidebarVisible: Bool = true
    @AppStorage("facet.notes.sidebarLabelsExpanded") private var isLabelsSectionExpanded: Bool = true
    @AppStorage("facet.notes.sidebarColorsExpanded") private var isColorsSectionExpanded: Bool = true

    @State private var scope: NotesBoardScope = .notes
    @State private var searchText: String = ""
    @State private var selectedColorFilter: NoteColor? = nil
    @State private var composerFocusTrigger: Int = 0
    @State private var composerCommitTrigger: Int = 0

    @State private var scaleFeedback: Int?
    @State private var editing = BoardEditing()
    @State private var rootAnchorBox = NoteViewAnchorBox()
    @State private var showLabelsEditorSheet: Bool = false
    @State private var showEmptyTrashConfirm: Bool = false

    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var layoutMode: NotesBoardLayoutMode {
        NotesBoardLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

    private var metrics: NoteEditorLayoutMetrics {
        NoteEditorLayoutMetrics(uiScale: commandBus.detailUIScale, bodyFontSizePx: commandBus.bodyFontSizePx)
    }

    private var s: CGFloat { metrics.scale }
    private var fs: CGFloat { metrics.textScale }

    private var canShowComposer: Bool {
        switch scope {
        case .notes, .label, .color: return true
        case .floating, .archive, .trash: return false
        }
    }

    private var currentScopeLabel: String? {
        if case .label(let name) = scope { return name }
        return nil
    }

    private var hasActiveSearchOrColorFilter: Bool {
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

    private func openNoteEditor(note: NoteItem, anchor: NoteViewAnchorBox) {
        guard !note.isTrashed else { return }
        composerCommitTrigger &+= 1
        isSearchFocused = false
        editing.open(note, anchor: anchor, root: rootAnchorBox)
    }

    // MARK: - Main Board Canvas

    private func boardCanvas(partitioned: PartitionedNotes) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: nscaled(22, by: s)) {
                if canShowComposer {
                    NoteComposerView(
                        store: store,
                        scope: scope,
                        focusTrigger: composerFocusTrigger,
                        commitTrigger: composerCommitTrigger,
                        onExpandedChange: { expanded in
                            commandBus.isComposerExpanded = expanded
                        }
                    )
                    .frame(maxWidth: .infinity)
                }

                if scope == .trash {
                    trashBanner
                        .frame(maxWidth: .infinity)
                }

                if let color = selectedColorFilter {
                    activeColorFilterChip(color)
                }

                if partitioned.isEmpty {
                    emptyStateView
                } else {
                    if !partitioned.pinned.isEmpty {
                        notesSection(
                            title: "ピン留め",
                            items: partitioned.pinned
                        )
                    }

                    if !partitioned.others.isEmpty {
                        let header: String? = (!partitioned.pinned.isEmpty) ? "その他" : nil
                        notesSection(
                            title: header,
                            items: partitioned.others
                        )
                    }

                    if !partitioned.archived.isEmpty {
                        notesSection(
                            title: "アーカイブ済み",
                            items: partitioned.archived
                        )
                    }
                }
            }
            .padding(.horizontal, nscaled(24, by: s))
            .padding(.top, nscaled(20, by: s))
            .padding(.bottom, nscaled(40, by: s))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            composerCommitTrigger &+= 1
        }
    }

    private var trashBanner: some View {
        HStack(spacing: nscaled(12, by: s)) {
            Image(systemName: "trash")
                .font(.system(size: nfont(13, by: s)))
                .foregroundStyle(.secondary)
            Text("ゴミ箱内のメモは復元、または完全に削除できます。")
                .font(.system(size: nfont(12.5, by: fs)))
                .foregroundStyle(.secondary)
            if store.trashedCount > 0 {
                Button("ゴミ箱を空にする") {
                    showEmptyTrashConfirm = true
                }
                .buttonStyle(.plain)
                .font(.system(size: nfont(12.5, by: fs), weight: .semibold))
                .foregroundStyle(Color(red: 0.96, green: 0.60, blue: 0.18))
                .padding(.horizontal, nscaled(8, by: s))
                .padding(.vertical, nscaled(3, by: s))
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: nscaled(6, by: s), style: .continuous))
            }
        }
        .padding(.vertical, nscaled(4, by: s))
    }

    private func activeColorFilterChip(_ color: NoteColor) -> some View {
        HStack(spacing: nscaled(6, by: s)) {
            Circle()
                .fill(color == .neutral ? Color.secondary.opacity(0.4) : color.swatchColor)
                .frame(width: nscaled(8, by: s), height: nscaled(8, by: s))
            Text("色: \(color.label)")
                .font(.system(size: nfont(11.5, by: fs), weight: .medium))
            Button {
                selectedColorFilter = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: nfont(9, by: s), weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, nscaled(10, by: s))
        .padding(.vertical, nscaled(4, by: s))
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    // MARK: - Notes Sections (True Dynamic-Height Masonry or List)

    private func notesSection(title: String?, items: [NoteItem]) -> some View {
        NotesSection(store: store, layoutMode: layoutMode, editorID: editing.session?.noteID,
            title: title, items: items, open: openNoteEditor, selectLabel: { scope = .label($0) })
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: nscaled(12, by: s)) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
                    .frame(width: nscaled(64, by: s), height: nscaled(64, by: s))
                Image(systemName: emptyIconName)
                    .font(.system(size: nfont(26, by: s), weight: .light))
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: nscaled(4, by: s)) {
                Text(emptyTitle)
                    .font(.system(size: nfont(14.5, by: fs), weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(emptySubtitle)
                    .font(.system(size: nfont(12, by: fs)))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }

            if hasActiveSearchOrColorFilter {
                Button("フィルタをクリア") {
                    searchText = ""
                    selectedColorFilter = nil
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    private var emptyIconName: String {
        if hasActiveSearchOrColorFilter { return "magnifyingglass" }
        switch scope {
        case .notes:    return "lightbulb"
        case .floating: return "macwindow.on.rectangle"
        case .label:    return "tag"
        case .color:    return "paintpalette"
        case .archive:  return "archivebox"
        case .trash:    return "trash"
        }
    }

    private var emptyTitle: String {
        if hasActiveSearchOrColorFilter { return "一致するメモがありません" }
        switch scope {
        case .notes:            return "追加したメモがここに表示されます"
        case .floating:         return "表示中のデスクトップ付箋はありません"
        case .label(let name):  return "「\(name)」のメモはまだありません"
        case .color(let color): return "「\(color.label)」のメモはまだありません"
        case .archive:          return "アーカイブしたメモがここに表示されます"
        case .trash:            return "ゴミ箱にメモはありません"
        }
    }

    private var emptySubtitle: String {
        if hasActiveSearchOrColorFilter { return "検索キーワードや色フィルタを変更してください" }
        switch scope {
        case .notes:
            if commandBus.quickNotePrefixes.isEmpty {
                return "上の入力欄から素早く保存できます（#タグ対応）"
            }
            let prefixExamples = commandBus.quickNotePrefixes.map { "「\($0) 」" }.joined(separator: "・")
            return "上の入力欄から作成するか、ランチャーで\(prefixExamples)に続けて素早く保存できます（#タグ対応）"
        case .floating:         return "各メモのホバーバーから付箋としてデスクトップに浮かせられます"
        case .label:            return "上の入力欄で作成するか、メモ内に「#\(currentScopeLabel ?? "タグ")」と入力すると自動分類されます"
        case .color(let color): return "上の入力欄から作成すると「\(color.label)」で保存されます"
        case .archive:          return "完了したメモをアーカイブするとボードをすっきり保てます"
        case .trash:            return "削除したメモは一時的にここへ移動します"
        }
    }

    // MARK: - Undo Toast Banner

    private func undoToastBanner(_ toast: NoteUndoToast) -> some View {
        HStack(spacing: nscaled(14, by: s)) {
            Text(toast.message)
                .font(.system(size: nfont(12.5, by: fs), weight: .medium))
                .foregroundStyle(.white)

            Button("元に戻す") {
                let restore = toast.restore
                store.dismissUndoToast()
                restore()
            }
            .buttonStyle(.plain)
            .font(.system(size: nfont(12.5, by: fs), weight: .semibold))
            .foregroundStyle(NoteColor.pinAccent)

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    store.dismissUndoToast()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: nfont(10, by: s), weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, nscaled(16, by: s))
        .padding(.vertical, nscaled(10, by: s))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(red: 0.19, green: 0.20, blue: 0.21))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.32), radius: 12, y: 4)
    }
}

private struct NotesSection: View {
    @ObservedObject var store: NoteStore
    let layoutMode: NotesBoardLayoutMode
    let editorID: UUID?
    let title: String?
    let items: [NoteItem]
    let open: (NoteItem, NoteViewAnchorBox) -> Void
    let selectLabel: (String) -> Void
    @Environment(\.notesUIScale) private var s
    @Environment(\.notesFontScale) private var fs

    var body: some View {
        VStack(alignment: .leading, spacing: nscaled(10, by: s)) {
            if let title {
                HStack(spacing: nscaled(6, by: s)) {
                    Text(title)
                        .font(.system(size: nfont(11, by: fs), weight: .semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                    Text("\(items.count)")
                        .font(.system(size: nfont(10.5, by: fs), weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, nscaled(4, by: s))
            }

            let labels = store.allLabels
            MasonryLayout(
                minColumnWidth: nscaled(228, by: s),
                maxColumns: 4,
                spacing: nscaled(14, by: s),
                forcedColumns: layoutMode == .list ? 1 : nil
            ) {
                ForEach(items) { note in
                    NoteCardView(
                        note: note,
                        availableLabels: labels,
                        isListLayout: layoutMode == .list,
                        isHiddenForHeroTransition: editorID == note.id,
                        actions: NoteCardActions(
                            onOpen: { anchor in
                                open(note, anchor)
                            },
                            onTogglePin: { store.togglePin(id: note.id) },
                            onToggleFloat: { store.toggleFloating(id: note.id) },
                            onToggleArchive: { store.toggleArchive(id: note.id) },
                            onSelectColor: { color in store.setColor(id: note.id, color: color) },
                            onToggleLabel: { label in store.toggleLabel(label, on: note.id) },
                            onCreateAndAddLabel: { newLabel in store.addLabel(newLabel, to: note.id) },
                            onRemoveLabel: { label in store.removeLabel(label, from: note.id) },
                            onTapLabel: { label in selectLabel(label) },
                            onDuplicate: { store.duplicateNote(id: note.id) },
                            onMoveToTrash: { store.moveToTrash(id: note.id) },
                            onRestoreFromTrash: { store.restoreFromTrash(id: note.id) },
                            onDeletePermanently: { store.deletePermanently(id: note.id) }
                        )
                    )
                }
            }
        }
        .frame(maxWidth: layoutMode == .list ? nscaled(600, by: s) : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

}

// MARK: - Isolated GPU-Accelerated Card Zoom Editor Overlay

private struct BoardEditing {
    private(set) var session: NoteEditorSession?

    @MainActor
    mutating func open(_ note: NoteItem, anchor: NoteViewAnchorBox, root: NoteViewAnchorBox) {
        session = NoteEditorSession(noteID: note.id, sourceFrame: anchor.frame(in: root), anchor: anchor)
    }

    mutating func close() { session = nil }
}

private struct NoteEditorSession: Equatable {
    let noteID: UUID
    let sourceFrame: CGRect?
    let anchor: NoteViewAnchorBox

    static func == (lhs: NoteEditorSession, rhs: NoteEditorSession) -> Bool {
        lhs.noteID == rhs.noteID && lhs.sourceFrame == rhs.sourceFrame
    }
}

/// Self-contained overlay that owns all open/close animation state so the parent
/// `NotesBoardView` and its masonry grid are never re-evaluated during transitions.
/// Uses pure GPU transforms (`scaleEffect` + `offset` + `opacity`) over a Metal-cached
/// static preview during the 140–190ms motion, deferring heavy `TextEditor` (`NSTextView`)
/// creation until expansion completes and unmounting it immediately when closing.
private struct NoteEditorZoomOverlayView: View {
    private static let openDuration: Double = 0.19
    private static let closeDuration: Double = 0.14

    let note: NoteItem
    let sourceFrame: CGRect?
    let cardAnchor: NoteViewAnchorBox
    let rootAnchor: NoteViewAnchorBox
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus
    let onJumpToLabel: (String) -> Void
    let onDismissComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isExpanded: Bool = false
    @State private var isInteractive: Bool = false
    @State private var isClosing: Bool = false
    @State private var returnFrame: CGRect?
    @State private var fadeToCenter: Bool = false
    @State private var pendingWorkItem: DispatchWorkItem?

    private var metrics: NoteEditorLayoutMetrics {
        NoteEditorLayoutMetrics(uiScale: commandBus.detailUIScale, bodyFontSizePx: commandBus.bodyFontSizePx)
    }

    var body: some View {
        GeometryReader { geo in
            let m = metrics
            let boardSize = geo.size
            let targetWidth = min(m.sheetWidth, max(360, boardSize.width - 48))
            let targetHeight = min(m.sheetHeight, max(300, boardSize.height - 64))
            let cornerRadius = nscaled(12, by: m.scale)

            let anchorRect: CGRect? = fadeToCenter ? nil : (returnFrame ?? sourceFrame)
            let startScale: CGFloat = {
                guard let rect = anchorRect else { return 0.92 }
                return max(0.32, min(0.92, rect.width / max(1, targetWidth)))
            }()
            let startOffsetX: CGFloat = {
                guard let rect = anchorRect else { return 0 }
                return rect.midX - (boardSize.width / 2)
            }()
            let startOffsetY: CGFloat = {
                guard let rect = anchorRect else { return 0 }
                return rect.midY - (boardSize.height / 2)
            }()

            let currentScale: CGFloat = isExpanded ? 1.0 : startScale
            let currentOffsetX: CGFloat = isExpanded ? 0 : startOffsetX
            let currentOffsetY: CGFloat = isExpanded ? 0 : startOffsetY
            let cardOpacity: Double = (!isExpanded && anchorRect == nil) ? 0.0 : (isExpanded ? 1.0 : 0.88)

            ZStack {
                Color.black
                    .opacity(isExpanded ? (colorScheme == .dark ? 0.54 : 0.28) : 0.0)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        beginClose(returnToCard: true)
                    }

                Group {
                    if isInteractive {
                        NoteEditorSheet(
                            noteID: note.id,
                            store: store,
                            commandBus: commandBus,
                            overrideWidth: targetWidth,
                            overrideHeight: targetHeight,
                            onJumpToLabel: { label in
                                beginClose(returnToCard: false) {
                                    onJumpToLabel(label)
                                }
                            },
                            onClose: {
                                beginClose(returnToCard: true)
                            },
                            onCloseWithoutReturn: {
                                beginClose(returnToCard: false)
                            }
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(note.color.cardBorder(for: colorScheme, isHovered: true), lineWidth: 1.0)
                        )
                    } else {
                        NoteEditorStaticPreview(
                            note: note,
                            metrics: m,
                            width: targetWidth,
                            height: targetHeight
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(note.color.cardBorder(for: colorScheme, isHovered: true), lineWidth: 1.0)
                        )
                        .drawingGroup()
                    }
                }
                .frame(width: targetWidth, height: targetHeight)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.52 : 0.22),
                    radius: 22,
                    x: 0,
                    y: 10
                )
                .scaleEffect(currentScale)
                .offset(x: currentOffsetX, y: currentOffsetY)
                .opacity(cardOpacity)
            }
            .frame(width: boardSize.width, height: boardSize.height)
        }
        .onAppear {
            startOpenAnimation()
        }
        .onDisappear {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            commandBus.onRequestCloseEditor = nil
        }
    }

    private func startOpenAnimation() {
        fadeToCenter = (sourceFrame == nil)
        commandBus.onRequestCloseEditor = {
            beginClose(returnToCard: true)
        }

        DispatchQueue.main.async {
            guard !isClosing else { return }
            withAnimation(.timingCurve(0.2, 0.0, 0.0, 1.0, duration: Self.openDuration)) {
                isExpanded = true
            }
            let work = DispatchWorkItem {
                guard !isClosing else { return }
                isInteractive = true
            }
            pendingWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.openDuration, execute: work)
        }
    }

    private func beginClose(returnToCard: Bool, afterClose: (() -> Void)? = nil) {
        guard !isClosing else { return }
        isClosing = true
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        commandBus.onRequestCloseEditor = nil

        store.syncInlineHashtags(for: note.id)

        // Drop heavy AppKit TextEditor immediately before animating back to the card.
        isInteractive = false

        if returnToCard, let freshRect = cardAnchor.frame(in: rootAnchor) ?? sourceFrame {
            returnFrame = freshRect
            fadeToCenter = false
        } else {
            returnFrame = nil
            fadeToCenter = true
        }

        withAnimation(.timingCurve(0.3, 0.0, 0.8, 0.15, duration: Self.closeDuration)) {
            isExpanded = false
        }

        let work = DispatchWorkItem {
            onDismissComplete()
            afterClose?()
        }
        pendingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration + 0.01, execute: work)
    }
}
