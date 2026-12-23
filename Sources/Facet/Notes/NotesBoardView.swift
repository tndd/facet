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

    func requestFocusSearch() {
        focusSearchTrigger &+= 1
    }

    func requestFocusComposer() {
        focusComposerTrigger &+= 1
    }

    func requestToggleSidebar() {
        toggleSidebarTrigger &+= 1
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
    @State private var showColorFilterPopover: Bool = false

    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftColor: NoteColor = .neutral
    @State private var draftLabels: [String] = []
    @State private var draftPinned: Bool = false
    @State private var draftFloating: Bool = false
    @State private var isComposerExpanded: Bool = false
    @State private var showComposerColors: Bool = false
    @State private var showComposerLabels: Bool = false

    @State private var editingNoteID: UUID?
    @State private var showLabelsEditorSheet: Bool = false
    @State private var showEmptyTrashConfirm: Bool = false

    @FocusState private var focusedField: BoardFocusField?
    @Environment(\.colorScheme) private var colorScheme

    private enum BoardFocusField: Hashable {
        case search
        case composerTitle
        case composerBody
    }

    private var layoutMode: NotesBoardLayoutMode {
        NotesBoardLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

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

    private var currentScopeColor: NoteColor? {
        if case .color(let color) = scope { return color }
        return nil
    }

    private var hasActiveSearchOrColorFilter: Bool {
        selectedColorFilter != nil || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var topBarTitle: String {
        switch scope {
        case .notes:            return "メモ"
        case .floating:         return "付箋"
        case .label(let name):  return name
        case .color(let color): return color.label
        case .archive:          return "アーカイブ"
        case .trash:            return "ゴミ箱"
        }
    }

    var body: some View {
        let partitioned = store.partitionedNotes(
            scope: scope,
            searchText: searchText,
            colorFilter: selectedColorFilter
        )

        ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                topNavigationBar
                Divider().opacity(colorScheme == .dark ? 0.28 : 0.55)

                HStack(spacing: 0) {
                    if isSidebarVisible {
                        keepSidebar
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }

                    boardCanvas(partitioned: partitioned)
                }
            }
            .background(NoteColor.boardCanvasBackground(for: colorScheme))
            .ignoresSafeArea(.container, edges: .top)

            // Google Keep-style bottom-left Undo Toast
            if let toast = store.undoToast {
                undoToastBanner(toast)
                    .padding(.leading, isSidebarVisible ? 244 : 24)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isSidebarVisible)
        .animation(.spring(response: 0.25, dampingFraction: 0.88), value: store.undoToast)
        .onChange(of: focusedField) { _, newField in
            if newField == .composerBody || newField == .composerTitle {
                expandComposerIfNeeded()
            }
        }
        .onChange(of: scope) { _, newScope in
            if case .color = newScope {
                selectedColorFilter = nil
            }
            // Pre-seed composer label/color when entering a specific label or color view
            if !isComposerExpanded {
                switch newScope {
                case .label(let lbl):
                    draftLabels = [lbl]
                    draftColor = .neutral
                case .color(let color):
                    draftLabels = []
                    draftColor = color
                default:
                    draftLabels = []
                    draftColor = .neutral
                }
            }
        }
        .onChange(of: commandBus.focusSearchTrigger) { _, _ in
            focusedField = .search
        }
        .onChange(of: commandBus.focusComposerTrigger) { _, _ in
            if !canShowComposer {
                scope = .notes
            }
            expandComposerIfNeeded()
            DispatchQueue.main.async {
                focusedField = .composerBody
            }
        }
        .onChange(of: commandBus.toggleSidebarTrigger) { _, _ in
            withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                isSidebarVisible.toggle()
            }
        }
        .sheet(
            isPresented: Binding(
                get: { editingNoteID != nil },
                set: { if !$0 { editingNoteID = nil } }
            )
        ) {
            if let id = editingNoteID {
                NoteEditorSheet(
                    noteID: id,
                    store: store,
                    onJumpToLabel: { label in
                        editingNoteID = nil
                        scope = .label(label)
                    },
                    onClose: {
                        editingNoteID = nil
                    }
                )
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

    // MARK: - Top Navigation Bar (Centered Search Bar)

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            // Left: Sidebar toggle + Emblem + Section Title
            HStack(spacing: 10) {
                NoteIconButton(
                    systemName: "line.3.horizontal",
                    helpText: isSidebarVisible ? "サイドバーを隠す" : "サイドバーを表示",
                    size: 30,
                    iconSize: 13.5
                ) {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        isSidebarVisible.toggle()
                    }
                }

                if scope == .notes {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.00, green: 0.82, blue: 0.22),
                                        Color(red: 0.96, green: 0.67, blue: 0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)
                    .shadow(color: Color.orange.opacity(0.24), radius: 2, y: 1)
                } else if case .color(let color) = scope {
                    Circle()
                        .fill(color == .neutral ? (colorScheme == .dark ? Color(white: 0.24) : Color.white) : color.swatchColor)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(color == .neutral ? 0.35 : 0.18), lineWidth: 1)
                        )
                }

                Text(topBarTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.leading, 76)
            .frame(minWidth: 196, alignment: .leading)

            Spacer(minLength: 8)

            // Centered Keep-style search bar
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(focusedField == .search ? .primary : .secondary)

                TextField("検索（テキストや #タグ）", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($focusedField, equals: .search)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("検索をクリア")
                } else if focusedField != .search {
                    Text("⌘F")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 36)
            .frame(maxWidth: 500)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(searchBarBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        focusedField == .search
                            ? Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16)
                            : Color.clear,
                        lineWidth: 1
                    )
            )

            Spacer(minLength: 8)

            // Right utility actions (balanced width so the search bar stays visually centered)
            HStack(spacing: 4) {
                if currentScopeColor == nil {
                    NoteIconButton(
                        systemName: selectedColorFilter != nil ? "paintpalette.fill" : "paintpalette",
                        helpText: "色で絞り込み",
                        isActive: selectedColorFilter != nil,
                        activeColor: selectedColorFilter?.swatchColor ?? .accentColor,
                        size: 30,
                        iconSize: 13.5
                    ) {
                        showColorFilterPopover.toggle()
                    }
                    .popover(isPresented: $showColorFilterPopover, arrowEdge: .bottom) {
                        colorFilterPopoverContent
                    }
                }

                NoteIconButton(
                    systemName: layoutMode == .grid ? "rectangle.grid.1x2" : "square.grid.2x2",
                    helpText: layoutMode == .grid ? "リスト表示に切替" : "グリッド表示に切替",
                    size: 30,
                    iconSize: 13.5
                ) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        layoutModeRaw = (layoutMode == .grid ? NotesBoardLayoutMode.list : .grid).rawValue
                    }
                }
            }
            .padding(.trailing, 16)
            .frame(minWidth: 196, alignment: .trailing)
        }
        .frame(height: 56)
        .background(NoteColor.boardCanvasBackground(for: colorScheme))
    }

    private var searchBarBackground: Color {
        if focusedField == .search {
            return colorScheme == .dark ? Color.white.opacity(0.13) : Color.white
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
    }

    private var colorFilterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("色で絞り込み")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedColorFilter != nil {
                    Button("解除") {
                        selectedColorFilter = nil
                        showColorFilterPopover = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 4) {
                ForEach(NoteColor.allCases) { color in
                    NoteColorSwatchButton(
                        color: color,
                        isSelected: selectedColorFilter == color,
                        diameter: 22
                    ) {
                        selectedColorFilter = (selectedColorFilter == color) ? nil : color
                        showColorFilterPopover = false
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Authentic Google Keep Left Sidebar (Right-Rounded Amber Pill)

    private var keepSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sidebarRow(
                    title: "メモ",
                    icon: "lightbulb",
                    isSelected: scope == .notes,
                    count: store.activeNotesCount
                ) {
                    selectScope(.notes)
                }

                sidebarRow(
                    title: "付箋",
                    icon: "macwindow.on.rectangle",
                    isSelected: scope == .floating,
                    count: store.floatingNotes.count
                ) {
                    selectScope(.floating)
                }

                // Collapsible Labels (`#タグ`) section
                Divider()
                    .opacity(colorScheme == .dark ? 0.22 : 0.45)
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.vertical, 6)

                KeepSidebarSectionHeader(
                    title: "ラベル",
                    isExpanded: $isLabelsSectionExpanded,
                    trailingActionIcon: "pencil",
                    trailingActionHelp: "ラベルを編集",
                    onTrailingAction: { showLabelsEditorSheet = true }
                )

                if isLabelsSectionExpanded {
                    let labels = store.allLabels
                    ForEach(labels, id: \.self) { label in
                        sidebarRow(
                            title: label,
                            icon: "tag",
                            isSelected: scope == .label(label),
                            count: store.noteCount(forLabel: label)
                        ) {
                            selectScope(.label(label))
                        }
                    }

                    sidebarRow(
                        title: "ラベルの編集",
                        icon: "pencil",
                        isSelected: false,
                        count: nil
                    ) {
                        showLabelsEditorSheet = true
                    }
                }

                // Collapsible Color categories section
                Divider()
                    .opacity(colorScheme == .dark ? 0.22 : 0.45)
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.vertical, 6)

                KeepSidebarSectionHeader(
                    title: "色",
                    isExpanded: $isColorsSectionExpanded
                )

                if isColorsSectionExpanded {
                    ForEach(NoteColor.allCases.filter { $0 != .neutral }) { color in
                        KeepSidebarColorRowButton(
                            color: color,
                            isSelected: scope == .color(color),
                            count: store.noteCount(forColor: color)
                        ) {
                            selectScope(.color(color))
                        }
                    }
                }

                Divider()
                    .opacity(colorScheme == .dark ? 0.22 : 0.45)
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.vertical, 6)

                sidebarRow(
                    title: "アーカイブ",
                    icon: "archivebox",
                    isSelected: scope == .archive,
                    count: store.archivedCount > 0 ? store.archivedCount : nil
                ) {
                    selectScope(.archive)
                }

                sidebarRow(
                    title: "ゴミ箱",
                    icon: "trash",
                    isSelected: scope == .trash,
                    count: store.trashedCount > 0 ? store.trashedCount : nil
                ) {
                    selectScope(.trash)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 20)
            .padding(.trailing, 10)
        }
        .frame(width: 224)
        .frame(maxHeight: .infinity)
    }

    private func sidebarRow(
        title: String,
        icon: String,
        isSelected: Bool,
        count: Int?,
        action: @escaping () -> Void
    ) -> some View {
        KeepSidebarRowButton(
            title: title,
            icon: icon,
            isSelected: isSelected,
            count: count,
            action: action
        )
    }

    private func selectScope(_ next: NotesBoardScope) {
        if isComposerExpanded {
            collapseAndCommitComposer()
        }
        scope = next
    }

    // MARK: - Main Board Canvas

    private func boardCanvas(partitioned: PartitionedNotes) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if canShowComposer {
                    composerSection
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
                            count: partitioned.pinned.count,
                            items: partitioned.pinned
                        )
                    }

                    if !partitioned.others.isEmpty {
                        let header: String? = (!partitioned.pinned.isEmpty) ? "その他" : nil
                        notesSection(
                            title: header,
                            count: partitioned.others.count,
                            items: partitioned.others
                        )
                    }

                    if !partitioned.archived.isEmpty {
                        notesSection(
                            title: "アーカイブ済み",
                            count: partitioned.archived.count,
                            items: partitioned.archived
                        )
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if isComposerExpanded {
                collapseAndCommitComposer()
            }
        }
    }

    private var trashBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text("ゴミ箱内のメモは復元、または完全に削除できます。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            if store.trashedCount > 0 {
                Button("ゴミ箱を空にする") {
                    showEmptyTrashConfirm = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color(red: 0.96, green: 0.60, blue: 0.18))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.vertical, 4)
    }

    private func activeColorFilterChip(_ color: NoteColor) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color == .neutral ? Color.secondary.opacity(0.4) : color.swatchColor)
                .frame(width: 8, height: 8)
            Text("色: \(color.label)")
                .font(.system(size: 11.5, weight: .medium))
            Button {
                selectedColorFilter = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    // MARK: - Centered Google Keep-Style Composer Card

    private var composerSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isComposerExpanded {
                HStack(alignment: .center, spacing: 8) {
                    TextField("タイトル", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .semibold))
                        .focused($focusedField, equals: .composerTitle)

                    NoteIconButton(
                        systemName: draftPinned ? "pin.fill" : "pin",
                        helpText: draftPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: draftPinned,
                        activeColor: Color(red: 0.96, green: 0.76, blue: 0.18),
                        size: 26,
                        iconSize: 12
                    ) {
                        draftPinned.toggle()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
            }

            HStack(alignment: .center, spacing: 10) {
                TextField(
                    isComposerExpanded ? "メモを入力…（#タグ でラベル追加）" : "メモを入力…",
                    text: $draftBody,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(4)
                .lineLimit(isComposerExpanded ? 3...12 : 1...1)
                .focused($focusedField, equals: .composerBody)
                .padding(.vertical, isComposerExpanded ? 4 : 11)

                if !isComposerExpanded {
                    HStack(spacing: 4) {
                        NoteIconButton(
                            systemName: "rectangle.badge.plus",
                            helpText: "デスクトップ付箋として新規作成",
                            size: 28,
                            iconSize: 13
                        ) {
                            draftFloating = true
                            expandComposerIfNeeded()
                            focusedField = .composerBody
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            // Live `#tag` autocomplete strip while typing `#...`
            if isComposerExpanded, let prefix = NoteTagParser.trailingTagPrefix(in: draftBody) {
                InlineHashtagSuggestionStrip(
                    prefix: prefix,
                    existingLabels: store.allLabels
                ) { chosen in
                    applyComposerHashtagSuggestion(chosen)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }

            // Attached label chips in composer
            if isComposerExpanded && !draftLabels.isEmpty {
                FlowTagLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                    ForEach(draftLabels, id: \.self) { label in
                        NoteLabelChip(name: label, onRemove: {
                            draftLabels.removeAll { $0.caseInsensitiveCompare(label) == .orderedSame }
                        })
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            if isComposerExpanded {
                HStack(spacing: 4) {
                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: draftColor != .neutral,
                        activeColor: draftColor.swatchColor,
                        size: 28,
                        iconSize: 12.5
                    ) {
                        showComposerColors.toggle()
                    }
                    .popover(isPresented: $showComposerColors, arrowEdge: .bottom) {
                        NoteColorPickerPopover(selectedColor: draftColor) { color in
                            draftColor = color
                            showComposerColors = false
                        }
                    }

                    NoteIconButton(
                        systemName: "tag",
                        helpText: "ラベルを追加",
                        isActive: !draftLabels.isEmpty || showComposerLabels,
                        size: 28,
                        iconSize: 12
                    ) {
                        showComposerLabels.toggle()
                    }
                    .popover(isPresented: $showComposerLabels, arrowEdge: .bottom) {
                        NoteLabelPickerPopover(
                            availableLabels: store.allLabels,
                            selectedLabels: draftLabels,
                            onToggle: { label in
                                toggleDraftLabel(label)
                            },
                            onCreateAndAdd: { newLabel in
                                if let canonical = store.addManagedLabel(newLabel) {
                                    addDraftLabel(canonical)
                                }
                            }
                        )
                    }

                    NoteIconButton(
                        systemName: draftFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                        helpText: draftFloating ? "作成時に付箋として表示（オン）" : "作成時にデスクトップ付箋で出す",
                        isActive: draftFloating,
                        size: 28,
                        iconSize: 12.5
                    ) {
                        draftFloating.toggle()
                    }

                    Spacer()

                    Button("閉じる") {
                        collapseAndCommitComposer()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())

                    Button {
                        commitDraft()
                        resetComposer(collapse: true)
                    } label: {
                        Text("追加")
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDraftEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: 560)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(draftColor.cardBackground(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    draftColor.cardBorder(for: colorScheme, isHovered: isComposerExpanded),
                    lineWidth: isComposerExpanded ? 1.0 : 0.9
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? (isComposerExpanded ? 0.42 : 0.28) : (isComposerExpanded ? 0.11 : 0.06)),
            radius: isComposerExpanded ? 14 : 6,
            x: 0,
            y: isComposerExpanded ? 5 : 2
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            if !isComposerExpanded {
                expandComposerIfNeeded()
                focusedField = .composerBody
            }
        }
    }

    // MARK: - Notes Sections (True Dynamic-Height Masonry or List)

    private func notesSection(title: String?, count: Int, items: [NoteItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, 4)
            }

            MasonryLayout(
                minColumnWidth: 228,
                maxColumns: 4,
                spacing: 14,
                forcedColumns: layoutMode == .list ? 1 : nil
            ) {
                ForEach(items) { note in
                    NoteCardView(
                        note: note,
                        availableLabels: store.allLabels,
                        isListLayout: layoutMode == .list,
                        onOpen: {
                            if isComposerExpanded {
                                collapseAndCommitComposer()
                            }
                            if !note.isTrashed {
                                editingNoteID = note.id
                            }
                        },
                        onTogglePin: { store.togglePin(id: note.id) },
                        onToggleFloat: { store.toggleFloating(id: note.id) },
                        onToggleArchive: { store.toggleArchive(id: note.id) },
                        onSelectColor: { color in store.setColor(id: note.id, color: color) },
                        onToggleLabel: { label in store.toggleLabel(label, on: note.id) },
                        onCreateAndAddLabel: { newLabel in
                            store.addLabel(newLabel, to: note.id)
                        },
                        onRemoveLabel: { label in store.removeLabel(label, from: note.id) },
                        onTapLabel: { label in scope = .label(label) },
                        onDuplicate: { store.duplicateNote(id: note.id) },
                        onMoveToTrash: { store.moveToTrash(id: note.id) },
                        onRestoreFromTrash: { store.restoreFromTrash(id: note.id) },
                        onDeletePermanently: { store.deletePermanently(id: note.id) }
                    )
                }
            }
        }
        .frame(maxWidth: layoutMode == .list ? 600 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
                    .frame(width: 64, height: 64)
                Image(systemName: emptyIconName)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: 4) {
                Text(emptyTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(emptySubtitle)
                    .font(.system(size: 12))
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
        case .notes:            return "上の入力欄から作成するか、ランチャーで「k 」に続けて素早く保存できます（#タグ対応）"
        case .floating:         return "各メモのホバーバーから付箋としてデスクトップに浮かせられます"
        case .label:            return "上の入力欄で作成するか、メモ内に「#\(currentScopeLabel ?? "タグ")」と入力すると自動分類されます"
        case .color(let color): return "上の入力欄から作成すると「\(color.label)」で保存されます"
        case .archive:          return "完了したメモをアーカイブするとボードをすっきり保てます"
        case .trash:            return "削除したメモは一時的にここへ移動します"
        }
    }

    // MARK: - Undo Toast Banner

    private func undoToastBanner(_ toast: NoteUndoToast) -> some View {
        HStack(spacing: 14) {
            Text(toast.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)

            Button("元に戻す") {
                let restore = toast.restore
                store.dismissUndoToast()
                restore()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color(red: 1.00, green: 0.80, blue: 0.25))

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    store.dismissUndoToast()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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

    // MARK: - Composer Helpers

    private var isDraftEmpty: Bool {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func expandComposerIfNeeded() {
        if !isComposerExpanded {
            if let lbl = currentScopeLabel {
                addDraftLabel(lbl)
            }
            if let col = currentScopeColor {
                draftColor = col
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isComposerExpanded = true
            }
        }
    }

    private func addDraftLabel(_ label: String) {
        let norm = NoteTagParser.normalize(label)
        guard !norm.isEmpty else { return }
        if !draftLabels.contains(where: { $0.caseInsensitiveCompare(norm) == .orderedSame }) {
            draftLabels.append(norm)
        }
    }

    private func toggleDraftLabel(_ label: String) {
        if let idx = draftLabels.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) {
            draftLabels.remove(at: idx)
        } else {
            draftLabels.append(label)
        }
    }

    private func applyComposerHashtagSuggestion(_ label: String) {
        // Strip the trailing `#prefix` token cleanly and attach the chosen label chip
        if let hashIdx = draftBody.lastIndex(of: "#") {
            draftBody = String(draftBody[..<hashIdx]).trimmingCharacters(in: .whitespaces)
        }
        if let canonical = store.addManagedLabel(label) {
            addDraftLabel(canonical)
        }
    }

    private func commitDraft() {
        guard !isDraftEmpty else { return }
        let parsedBody = NoteTagParser.parseQuickNote(draftBody)
        let titleTags = NoteTagParser.extractTags(from: draftTitle)
        let combinedLabels = draftLabels + titleTags + parsedBody.tags

        store.createNote(
            title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            body: parsedBody.body,
            color: draftColor,
            labels: combinedLabels,
            isPinned: draftPinned,
            isFloating: draftFloating
        )
    }

    private func collapseAndCommitComposer() {
        commitDraft()
        resetComposer(collapse: true)
    }

    private func resetComposer(collapse: Bool) {
        draftTitle = ""
        draftBody = ""
        draftColor = currentScopeColor ?? .neutral
        draftLabels = currentScopeLabel.map { [$0] } ?? []
        draftPinned = false
        draftFloating = false
        showComposerColors = false
        showComposerLabels = false
        if collapse {
            focusedField = nil
            withAnimation(.spring(response: 0.22, dampingFraction: 0.90)) {
                isComposerExpanded = false
            }
        }
    }
}

// MARK: - Authentic Keep Sidebar Row (Right-Rounded Pill Highlight)

private struct KeepSidebarRowButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let count: Int?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private let pillShape = UnevenRoundedRectangle(
        topLeadingRadius: 0,
        bottomLeadingRadius: 0,
        bottomTrailingRadius: 22,
        topTrailingRadius: 22,
        style: .continuous
    )

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? NoteColor.sidebarActiveText(for: colorScheme) : .secondary)
                    .frame(width: 20, alignment: .center)

                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? NoteColor.sidebarActiveText(for: colorScheme) : .primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? NoteColor.sidebarActiveText(for: colorScheme).opacity(0.75) : Color.secondary.opacity(0.72))
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .frame(height: 40)
            .background(pillShape.fill(rowBackground))
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }

    private var rowBackground: Color {
        if isSelected {
            return NoteColor.sidebarActivePill(for: colorScheme)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05)
        }
        return .clear
    }
}

// MARK: - Collapsible Sidebar Section Header

private struct KeepSidebarSectionHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    var trailingActionIcon: String? = nil
    var trailingActionHelp: String? = nil
    var onTrailingAction: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(isHovered ? .secondary : .tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, height: 12)

                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isHovered ? .primary : .secondary)

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let icon = trailingActionIcon, let action = onTrailingAction, isHovered {
                NoteIconButton(
                    systemName: icon,
                    helpText: trailingActionHelp ?? "",
                    size: 20,
                    iconSize: 10,
                    action: action
                )
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Sidebar Color Category Row

private struct KeepSidebarColorRowButton: View {
    let color: NoteColor
    let isSelected: Bool
    let count: Int
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private let pillShape = UnevenRoundedRectangle(
        topLeadingRadius: 0,
        bottomLeadingRadius: 0,
        bottomTrailingRadius: 22,
        topTrailingRadius: 22,
        style: .continuous
    )

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(dotFill)
                        .frame(width: 13, height: 13)
                        .overlay(
                            Circle()
                                .strokeBorder(dotBorder, lineWidth: color == .neutral ? 1.1 : 0.8)
                        )
                }
                .frame(width: 20, alignment: .center)

                Text(color.label)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? activeTextColor : .primary.opacity(0.86))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? activeTextColor.opacity(0.75) : Color.secondary.opacity(0.72))
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .frame(height: 35)
            .background(pillShape.fill(rowBackground))
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }

    private var dotFill: Color {
        if color == .neutral {
            return colorScheme == .dark ? Color(white: 0.22) : Color.white
        }
        return color.swatchColor
    }

    private var dotBorder: Color {
        if color == .neutral {
            return Color.primary.opacity(colorScheme == .dark ? 0.42 : 0.28)
        }
        return color.swatchColor.opacity(0.35)
    }

    private var activeTextColor: Color {
        colorScheme == .dark ? .white : .primary
    }

    private var rowBackground: Color {
        if isSelected {
            if color == .neutral {
                return NoteColor.sidebarActivePill(for: colorScheme)
            }
            return color.swatchColor.opacity(colorScheme == .dark ? 0.26 : 0.20)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05)
        }
        return .clear
    }
}

// MARK: - Dynamic-Height Note Card (Google Keep Visual Fidelity)

private struct NoteCardView: View {
    let note: NoteItem
    let availableLabels: [String]
    let isListLayout: Bool
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onToggleFloat: () -> Void
    let onToggleArchive: () -> Void
    let onSelectColor: (NoteColor) -> Void
    let onToggleLabel: (String) -> Void
    let onCreateAndAddLabel: (String) -> Void
    let onRemoveLabel: (String) -> Void
    let onTapLabel: (String) -> Void
    let onDuplicate: () -> Void
    let onMoveToTrash: () -> Void
    let onRestoreFromTrash: () -> Void
    let onDeletePermanently: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false
    @State private var showColorPopover: Bool = false
    @State private var showLabelPopover: Bool = false
    @State private var justCopied: Bool = false

    private var showControls: Bool {
        isHovered || showColorPopover || showLabelPopover
    }

    private var isShortSingleLineNote: Bool {
        note.title.isEmpty && note.body.count <= 42 && !note.body.contains("\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Title & Body (grows naturally from 1 line up to ~22 lines!)
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 7) {
                    if !note.title.isEmpty {
                        Text(note.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineSpacing(3)
                            .lineLimit(3)
                            .padding(.trailing, note.isTrashed ? 0 : 24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !note.body.isEmpty {
                        Text(note.body)
                            .font(.system(size: isShortSingleLineNote ? 14 : 13.5))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineSpacing(4)
                            .lineLimit(isListLayout ? 10 : 22)
                            .padding(.trailing, (note.title.isEmpty && !note.isTrashed) ? 24 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Top-right Pin button (visible when pinned OR hovered, hidden in Trash)
                if !note.isTrashed && (note.isPinned || showControls) {
                    NoteIconButton(
                        systemName: note.isPinned ? "pin.fill" : "pin",
                        helpText: note.isPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: note.isPinned,
                        activeColor: Color(red: 0.96, green: 0.76, blue: 0.18),
                        size: 24,
                        iconSize: 11.5
                    ) {
                        onTogglePin()
                    }
                    .offset(x: 4, y: -4)
                    .transition(.opacity)
                }
            }

            // Label chips + floating badge (only takes space when present!)
            if !note.labels.isEmpty || note.isFloating {
                FlowTagLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                    if note.isFloating && !note.isTrashed {
                        HStack(spacing: 3) {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 9, weight: .semibold))
                            Text("付箋中")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.96, green: 0.76, blue: 0.18))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(red: 0.96, green: 0.76, blue: 0.18).opacity(0.14), in: Capsule())
                    }

                    ForEach(note.labels, id: \.self) { label in
                        NoteLabelChip(
                            name: label,
                            onTap: { onTapLabel(label) },
                            onRemove: note.isTrashed ? nil : { onRemoveLabel(label) }
                        )
                    }
                }
                .padding(.top, 2)
            }

            // Compact hover toolbar (stays completely quiet at rest so cards look clean & varied in height)
            if note.isTrashed {
                trashCardToolbar
            } else {
                standardCardToolbar
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(note.color.cardBackground(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    note.color.cardBorder(
                        for: colorScheme,
                        isHovered: showControls,
                        isEmphasized: note.isFloating && !note.isTrashed
                    ),
                    lineWidth: (note.isFloating && !note.isTrashed) ? 1.3 : (showControls ? 1.0 : 0.85)
                )
        )
        .shadow(
            color: Color.black.opacity(cardShadowOpacity),
            radius: showControls ? 10 : 2,
            x: 0,
            y: showControls ? 4 : 1
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onOpen()
        }
        .contextMenu {
            cardContextMenu
        }
    }

    private var standardCardToolbar: some View {
        ZStack(alignment: .leading) {
            HStack {
                Spacer()
                Text(NoteTimestampFormatter.cardLabel(for: note.updatedAt))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary.opacity(0.85))
            }
            .opacity(showControls ? 0 : 1)

            HStack(spacing: 1) {
                NoteIconButton(
                    systemName: "paintpalette",
                    helpText: "背景色を変更",
                    isActive: showColorPopover,
                    activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                    size: 25,
                    iconSize: 11.5
                ) {
                    showColorPopover.toggle()
                }
                .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                    NoteColorPickerPopover(selectedColor: note.color) { color in
                        onSelectColor(color)
                        showColorPopover = false
                    }
                }

                NoteIconButton(
                    systemName: "tag",
                    helpText: "ラベルを追加・編集",
                    isActive: showLabelPopover,
                    size: 25,
                    iconSize: 11
                ) {
                    showLabelPopover.toggle()
                }
                .popover(isPresented: $showLabelPopover, arrowEdge: .bottom) {
                    NoteLabelPickerPopover(
                        availableLabels: availableLabels,
                        selectedLabels: note.labels,
                        onToggle: onToggleLabel,
                        onCreateAndAdd: onCreateAndAddLabel
                    )
                }

                NoteIconButton(
                    systemName: note.isArchived ? "tray.and.arrow.up" : "archivebox",
                    helpText: note.isArchived ? "アーカイブを解除" : "アーカイブ",
                    size: 25,
                    iconSize: 11
                ) {
                    onToggleArchive()
                }

                NoteIconButton(
                    systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                    helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                    isActive: note.isFloating,
                    activeColor: Color(red: 0.96, green: 0.76, blue: 0.18),
                    size: 25,
                    iconSize: 11
                ) {
                    onToggleFloat()
                }

                NoteIconButton(
                    systemName: justCopied ? "checkmark" : "doc.on.doc",
                    helpText: "テキストをコピー",
                    isActive: justCopied,
                    activeColor: .green,
                    size: 25,
                    iconSize: 10.5
                ) {
                    copyWithFeedback()
                }

                Spacer(minLength: 2)

                NoteIconButton(
                    systemName: "trash",
                    helpText: "ゴミ箱に移動",
                    isDestructive: true,
                    size: 25,
                    iconSize: 11
                ) {
                    onMoveToTrash()
                }
            }
            .opacity(showControls ? 1 : 0)
            .allowsHitTesting(showControls)
        }
        .frame(height: 24)
    }

    private var trashCardToolbar: some View {
        HStack(spacing: 4) {
            NoteIconButton(
                systemName: "arrow.uturn.backward",
                helpText: "メモを復元",
                activeColor: .accentColor,
                size: 25,
                iconSize: 11
            ) {
                onRestoreFromTrash()
            }

            NoteIconButton(
                systemName: "trash.slash",
                helpText: "完全に削除",
                isDestructive: true,
                size: 25,
                iconSize: 11
            ) {
                onDeletePermanently()
            }

            Spacer()

            if let trashedAt = note.trashedAt {
                Text("削除: \(NoteTimestampFormatter.cardLabel(for: trashedAt))")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(height: 24)
        .opacity(showControls ? 1 : 0.65)
    }

    @ViewBuilder
    private var cardContextMenu: some View {
        if note.isTrashed {
            Button {
                onRestoreFromTrash()
            } label: {
                Label("復元", systemImage: "arrow.uturn.backward")
            }
            Button(role: .destructive) {
                onDeletePermanently()
            } label: {
                Label("完全に削除", systemImage: "trash.slash")
            }
        } else {
            Button {
                onOpen()
            } label: {
                Label("編集", systemImage: "pencil")
            }
            Button {
                copyWithFeedback()
            } label: {
                Label("コピー", systemImage: "doc.on.doc")
            }

            Divider()

            Button {
                onTogglePin()
            } label: {
                Label(note.isPinned ? "ピン留めを解除" : "ピン留め", systemImage: note.isPinned ? "pin.slash" : "pin")
            }
            Button {
                onToggleArchive()
            } label: {
                Label(note.isArchived ? "アーカイブを解除" : "アーカイブ", systemImage: note.isArchived ? "tray.and.arrow.up" : "archivebox")
            }
            Button {
                onToggleFloat()
            } label: {
                Label(note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる", systemImage: "macwindow.on.rectangle")
            }

            Menu {
                ForEach(NoteColor.allCases) { color in
                    Button {
                        onSelectColor(color)
                    } label: {
                        if note.color == color {
                            Label(color.label, systemImage: "checkmark")
                        } else {
                            Text(color.label)
                        }
                    }
                }
            } label: {
                Label("背景色", systemImage: "paintpalette")
            }

            if !availableLabels.isEmpty {
                Menu {
                    ForEach(availableLabels, id: \.self) { label in
                        let has = note.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
                        Button {
                            onToggleLabel(label)
                        } label: {
                            if has {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    Label("ラベル", systemImage: "tag")
                }
            }

            Button {
                onDuplicate()
            } label: {
                Label("複製", systemImage: "plus.square.on.square")
            }

            Divider()

            Button(role: .destructive) {
                onMoveToTrash()
            } label: {
                Label("ゴミ箱に移動", systemImage: "trash")
            }
        }
    }

    private var cardShadowOpacity: Double {
        if colorScheme == .dark {
            return showControls ? 0.42 : 0.14
        }
        return showControls ? 0.10 : 0.03
    }

    private func copyWithFeedback() {
        NoteClipboard.copy(note)
        withAnimation(.easeOut(duration: 0.15)) {
            justCopied = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeOut(duration: 0.2)) {
                justCopied = false
            }
        }
    }
}

// MARK: - Spacious Google Keep-Style Modal Note Editor

private struct NoteEditorSheet: View {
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
                                activeColor: Color(red: 0.96, green: 0.76, blue: 0.18),
                                size: 28,
                                iconSize: 13
                            ) {
                                store.togglePin(id: noteID)
                            }

                            NoteIconButton(
                                systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                                helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                                isActive: note.isFloating,
                                activeColor: Color(red: 0.96, green: 0.76, blue: 0.18),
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
                            if let hashIdx = localBody.lastIndex(of: "#") {
                                localBody = String(localBody[..<hashIdx]).trimmingCharacters(in: .whitespaces)
                            }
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

// MARK: - Edit Labels Modal (Keep Authentic "ラベルの編集")

private struct NoteLabelsEditorSheet: View {
    @ObservedObject var store: NoteStore
    let onDeleted: (String) -> Void
    let onRenamed: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var newLabelName: String = ""
    @State private var editingLabel: String? = nil
    @State private var renameDraft: String = ""
    @FocusState private var newFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("ラベルの編集")
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 12)

            // Create new label input row
            HStack(spacing: 8) {
                NoteIconButton(
                    systemName: newLabelName.isEmpty ? "plus" : "xmark",
                    helpText: newLabelName.isEmpty ? "新規ラベル" : "クリア",
                    size: 24,
                    iconSize: 11.5
                ) {
                    if newLabelName.isEmpty {
                        newFieldFocused = true
                    } else {
                        newLabelName = ""
                    }
                }

                TextField("新しいラベルを作成…", text: $newLabelName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($newFieldFocused)
                    .onSubmit {
                        createNewLabel()
                    }

                if !NoteTagParser.normalize(newLabelName).isEmpty {
                    NoteIconButton(
                        systemName: "checkmark",
                        helpText: "作成",
                        isActive: true,
                        size: 24,
                        iconSize: 11.5
                    ) {
                        createNewLabel()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.45)

            ScrollView {
                VStack(spacing: 2) {
                    let labels = store.allLabels
                    if labels.isEmpty {
                        Text("ラベルはまだありません")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(labels, id: \.self) { label in
                            labelRow(label)
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
            }
            .frame(maxHeight: 240)

            Divider().opacity(0.45)

            HStack {
                Spacer()
                Button("完了") {
                    commitRenameIfEditing()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 320)
        .background(NoteColor.boardCanvasBackground(for: colorScheme))
        .onAppear {
            newFieldFocused = true
        }
        .background {
            Button("") { dismiss() }
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
        }
    }

    private func labelRow(_ label: String) -> some View {
        let isEditing = editingLabel == label
        return HStack(spacing: 8) {
            NoteIconButton(
                systemName: "trash",
                helpText: "ラベルを削除",
                isDestructive: true,
                size: 24,
                iconSize: 11
            ) {
                if editingLabel == label { editingLabel = nil }
                store.deleteLabel(label)
                onDeleted(label)
            }

            if isEditing {
                TextField("ラベル名", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit {
                        commitRenameIfEditing()
                    }
            } else {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editingLabel = label
                        renameDraft = label
                    }
            }

            if isEditing {
                NoteIconButton(
                    systemName: "checkmark",
                    helpText: "名前を保存",
                    isActive: true,
                    size: 24,
                    iconSize: 11.5
                ) {
                    commitRenameIfEditing()
                }
            } else {
                NoteIconButton(
                    systemName: "pencil",
                    helpText: "ラベル名を変更",
                    size: 24,
                    iconSize: 11
                ) {
                    editingLabel = label
                    renameDraft = label
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
    }

    private func createNewLabel() {
        let candidate = NoteTagParser.normalize(newLabelName)
        guard !candidate.isEmpty else { return }
        store.addManagedLabel(candidate)
        newLabelName = ""
    }

    private func commitRenameIfEditing() {
        guard let old = editingLabel else { return }
        let next = NoteTagParser.normalize(renameDraft)
        if !next.isEmpty && next != old {
            store.renameLabel(from: old, to: next)
            onRenamed(old, next)
        }
        editingLabel = nil
        renameDraft = ""
    }
}
