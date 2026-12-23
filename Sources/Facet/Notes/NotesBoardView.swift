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

    func requestFocusSearch() {
        focusSearchTrigger &+= 1
    }

    func requestFocusComposer() {
        focusComposerTrigger &+= 1
    }
}

// MARK: - Google Keep-Style Notes Board View

struct NotesBoardView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus

    @AppStorage("facet.notes.layoutMode") private var layoutModeRaw: String = NotesBoardLayoutMode.grid.rawValue

    @State private var searchText: String = ""
    @State private var selectedColorFilter: NoteColor? = nil
    @State private var showFloatingOnly: Bool = false
    @State private var showFilterPopover: Bool = false

    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftColor: NoteColor = .neutral
    @State private var draftPinned: Bool = false
    @State private var draftFloating: Bool = false
    @State private var isComposerExpanded: Bool = false
    @State private var showComposerColors: Bool = false

    @State private var editingNoteID: UUID?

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

    private var hasActiveFilter: Bool {
        selectedColorFilter != nil || showFloatingOnly || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let partitioned = store.partitionedNotes(
            searchText: searchText,
            colorFilter: selectedColorFilter,
            floatingOnly: showFloatingOnly
        )

        VStack(spacing: 0) {
            topNavigationBar
            Divider().opacity(colorScheme == .dark ? 0.35 : 0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    composerSection
                        .frame(maxWidth: .infinity)

                    if selectedColorFilter != nil || showFloatingOnly {
                        activeFilterBanner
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
                            notesSection(
                                title: partitioned.pinned.isEmpty ? nil : "その他",
                                count: partitioned.others.count,
                                items: partitioned.others
                            )
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 32)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isComposerExpanded {
                    collapseAndCommitComposer()
                }
            }
        }
        .background(NoteColor.boardCanvasBackground(for: colorScheme))
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: focusedField) { _, newField in
            if newField == .composerBody || newField == .composerTitle {
                if !isComposerExpanded {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        isComposerExpanded = true
                    }
                }
            }
        }
        .onChange(of: commandBus.focusSearchTrigger) { _, _ in
            focusedField = .search
        }
        .onChange(of: commandBus.focusComposerTrigger) { _, _ in
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isComposerExpanded = true
            }
            DispatchQueue.main.async {
                focusedField = .composerBody
            }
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

    // MARK: - Top Navigation Bar (Unified Titlebar)

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            // Brand title (cleared past macOS traffic lights)
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.98, green: 0.80, blue: 0.22),
                                    Color(red: 0.92, green: 0.64, blue: 0.12)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Image(systemName: "note.text")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                .shadow(color: Color.orange.opacity(0.22), radius: 2, y: 1)

                Text("メモ")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)

                if !store.notes.isEmpty {
                    Text("\(store.notes.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
            .padding(.leading, 76)

            Spacer(minLength: 8)

            // Centered Keep-style pill search bar
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(focusedField == .search ? Color.accentColor : .secondary)

                TextField("メモを検索…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focusedField, equals: .search)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("検索をクリア")
                } else if focusedField != .search {
                    Text("⌘F")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .frame(maxWidth: 400)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(searchBarBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        focusedField == .search
                            ? Color.accentColor.opacity(0.55)
                            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                        lineWidth: focusedField == .search ? 1.2 : 0.75
                    )
            )

            Spacer(minLength: 8)

            // Right utility actions: Filter & Grid/List toggle
            HStack(spacing: 4) {
                NoteIconButton(
                    systemName: (selectedColorFilter != nil || showFloatingOnly)
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle",
                    helpText: "フィルタ",
                    isActive: selectedColorFilter != nil || showFloatingOnly,
                    activeColor: selectedColorFilter?.swatchColor ?? .accentColor,
                    size: 28,
                    iconSize: 13.5
                ) {
                    showFilterPopover.toggle()
                }
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    filterPopoverContent
                }

                NoteIconButton(
                    systemName: layoutMode == .grid ? "rectangle.grid.1x2" : "square.grid.2x2",
                    helpText: layoutMode == .grid ? "リスト表示に切替" : "グリッド表示に切替",
                    size: 28,
                    iconSize: 13
                ) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        layoutModeRaw = (layoutMode == .grid ? NotesBoardLayoutMode.list : .grid).rawValue
                    }
                }
            }
            .padding(.trailing, 16)
        }
        .frame(height: 52)
        .background(NoteColor.toolbarSurface(for: colorScheme))
    }

    private var searchBarBackground: Color {
        if focusedField == .search {
            return colorScheme == .dark ? Color(white: 0.20) : Color.white
        }
        return colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
    }

    private var filterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("表示フィルタ")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedColorFilter != nil || showFloatingOnly {
                    Button("リセット") {
                        selectedColorFilter = nil
                        showFloatingOnly = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            Toggle(isOn: $showFloatingOnly) {
                Label("デスクトップ付箋のみ", systemImage: "macwindow.on.rectangle")
                    .font(.system(size: 12))
            }
            .toggleStyle(.checkbox)

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 6) {
                Text("色で絞り込み")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 4) {
                    ForEach(NoteColor.allCases) { color in
                        NoteColorSwatchButton(
                            color: color,
                            isSelected: selectedColorFilter == color,
                            diameter: 20
                        ) {
                            selectedColorFilter = (selectedColorFilter == color) ? nil : color
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 246)
    }

    private var activeFilterBanner: some View {
        HStack(spacing: 8) {
            if let color = selectedColorFilter {
                HStack(spacing: 5) {
                    Circle()
                        .fill(color == .neutral ? Color.secondary.opacity(0.4) : color.swatchColor)
                        .frame(width: 8, height: 8)
                    Text(color.label)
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
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())
            }

            if showFloatingOnly {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.accentColor)
                    Text("付箋表示中のみ")
                        .font(.system(size: 11.5, weight: .medium))
                    Button {
                        showFloatingOnly = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            }

            Spacer()
        }
        .frame(maxWidth: layoutMode == .list ? 600 : .infinity)
        .frame(maxWidth: .infinity)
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
                        activeColor: Color(red: 0.92, green: 0.65, blue: 0.12),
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
                    isComposerExpanded ? "メモを入力…" : "メモを入力…",
                    text: $draftBody,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(3.5)
                .lineLimit(isComposerExpanded ? 3...10 : 1...1)
                .focused($focusedField, equals: .composerBody)
                .padding(.vertical, isComposerExpanded ? 4 : 11)

                if !isComposerExpanded {
                    Text("⌘N")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, 16)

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
                        systemName: draftFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                        helpText: draftFloating ? "付箋表示をオン" : "作成時にデスクトップ付箋で出す",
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(draftColor.cardBackground(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    draftColor.cardBorder(for: colorScheme, isHovered: isComposerExpanded),
                    lineWidth: isComposerExpanded ? 1.0 : 0.85
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? (isComposerExpanded ? 0.34 : 0.22) : (isComposerExpanded ? 0.10 : 0.055)),
            radius: isComposerExpanded ? 14 : 7,
            x: 0,
            y: isComposerExpanded ? 5 : 2
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            if !isComposerExpanded {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    isComposerExpanded = true
                }
                focusedField = .composerBody
            }
        }
    }

    // MARK: - Notes Sections (Masonry Grid or Centered List)

    private func notesSection(title: String?, count: Int, items: [NoteItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.5)
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, 4)
            }

            MasonryLayout(
                minColumnWidth: 220,
                maxColumns: 5,
                spacing: 14,
                forcedColumns: layoutMode == .list ? 1 : nil
            ) {
                ForEach(items) { note in
                    NoteCardView(
                        note: note,
                        isListLayout: layoutMode == .list,
                        onOpen: {
                            if isComposerExpanded {
                                collapseAndCommitComposer()
                            }
                            editingNoteID = note.id
                        },
                        onTogglePin: { store.togglePin(id: note.id) },
                        onToggleFloat: { store.toggleFloating(id: note.id) },
                        onSelectColor: { color in store.setColor(id: note.id, color: color) },
                        onDuplicate: { store.duplicateNote(id: note.id) },
                        onDelete: { store.deleteNote(id: note.id) }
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
                    .frame(width: 60, height: 60)
                Image(systemName: hasActiveFilter ? "magnifyingglass" : "lightbulb")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: 4) {
                Text(hasActiveFilter ? "一致するメモがありません" : "メモはまだありません")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if hasActiveFilter {
                    Text("検索キーワードやフィルタ条件を変更してください")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("上の入力欄から作成するか、ランチャーで「n 」に続けて素早く保存できます")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }

            if hasActiveFilter {
                Button("フィルタをクリア") {
                    searchText = ""
                    selectedColorFilter = nil
                    showFloatingOnly = false
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    // MARK: - Composer Helpers

    private var isDraftEmpty: Bool {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commitDraft() {
        guard !isDraftEmpty else { return }
        store.createNote(
            title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            body: draftBody.trimmingCharacters(in: .whitespacesAndNewlines),
            color: draftColor,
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
        draftColor = .neutral
        draftPinned = false
        draftFloating = false
        showComposerColors = false
        if collapse {
            focusedField = nil
            withAnimation(.spring(response: 0.22, dampingFraction: 0.90)) {
                isComposerExpanded = false
            }
        }
    }
}

// MARK: - Individual Note Card (Hover-Revealed Chrome + Context Menu)

private struct NoteCardView: View {
    let note: NoteItem
    let isListLayout: Bool
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onToggleFloat: () -> Void
    let onSelectColor: (NoteColor) -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered: Bool = false
    @State private var showColorPopover: Bool = false
    @State private var justCopied: Bool = false

    private var showControls: Bool {
        isHovered || showColorPopover
    }

    /// Short titleless quick notes get slightly larger, more legible typography like Google Keep.
    private var isShortQuickNote: Bool {
        note.title.isEmpty && note.body.count <= 60 && !note.body.contains("\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Content area with subtle top-right pin overlay
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 6) {
                    if !note.title.isEmpty {
                        Text(note.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineSpacing(2.5)
                            .lineLimit(3)
                            .padding(.trailing, 24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !note.body.isEmpty {
                        Text(note.body)
                            .font(.system(size: isShortQuickNote ? 14 : 13))
                            .foregroundStyle(.primary.opacity(isShortQuickNote ? 0.92 : 0.84))
                            .lineSpacing(3.5)
                            .lineLimit(isListLayout ? 6 : 11)
                            .padding(.trailing, note.title.isEmpty ? 24 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Pin button: visible when pinned OR on hover
                if note.isPinned || showControls {
                    NoteIconButton(
                        systemName: note.isPinned ? "pin.fill" : "pin",
                        helpText: note.isPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: note.isPinned,
                        activeColor: Color(red: 0.92, green: 0.65, blue: 0.12),
                        size: 24,
                        iconSize: 11
                    ) {
                        onTogglePin()
                    }
                    .offset(x: 4, y: -4)
                    .transition(.opacity)
                }
            }

            // Footer: quiet metadata at rest, Keep-style action bar on hover
            ZStack(alignment: .leading) {
                // Resting metadata
                HStack(spacing: 6) {
                    if note.isFloating {
                        HStack(spacing: 3.5) {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("付箋中")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }

                    Spacer()

                    Text(NoteTimestampFormatter.cardLabel(for: note.updatedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .opacity(showControls ? 0 : 1)

                // Hover toolbar
                HStack(spacing: 2) {
                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: showColorPopover,
                        activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                        size: 26,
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
                        systemName: justCopied ? "checkmark" : "doc.on.doc",
                        helpText: "テキストをコピー",
                        isActive: justCopied,
                        activeColor: .green,
                        size: 26,
                        iconSize: 11
                    ) {
                        copyWithFeedback()
                    }

                    NoteIconButton(
                        systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                        helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "デスクトップに付箋として浮かせる",
                        isActive: note.isFloating,
                        size: 26,
                        iconSize: 11.5
                    ) {
                        onToggleFloat()
                    }

                    Spacer()

                    NoteIconButton(
                        systemName: "trash",
                        helpText: "削除",
                        isDestructive: true,
                        size: 26,
                        iconSize: 11
                    ) {
                        onDelete()
                    }
                }
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
            }
            .frame(height: 26)
            .padding(.top, 2)
        }
        .padding(.horizontal, 15)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(note.color.cardBackground(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    note.color.cardBorder(
                        for: colorScheme,
                        isHovered: showControls,
                        isEmphasized: note.isFloating
                    ),
                    lineWidth: note.isFloating ? 1.35 : (showControls ? 1.0 : 0.8)
                )
        )
        .shadow(
            color: Color.black.opacity(cardShadowOpacity),
            radius: showControls ? 10 : 3,
            x: 0,
            y: showControls ? 4 : 1
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onOpen()
        }
        .contextMenu {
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

            Button {
                onDuplicate()
            } label: {
                Label("複製", systemImage: "plus.square.on.square")
            }

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("削除", systemImage: "trash")
            }
        }
    }

    private var cardShadowOpacity: Double {
        if colorScheme == .dark {
            return showControls ? 0.34 : 0.14
        }
        return showControls ? 0.095 : 0.032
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
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var localTitle: String = ""
    @State private var localBody: String = ""
    @State private var didLoadInitial: Bool = false
    @State private var showColorPopover: Bool = false
    @State private var justCopied: Bool = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if let note = store.note(id: noteID) {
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
                                activeColor: Color(red: 0.92, green: 0.65, blue: 0.12),
                                size: 28,
                                iconSize: 13
                            ) {
                                store.togglePin(id: noteID)
                            }

                            NoteIconButton(
                                systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                                helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                                isActive: note.isFloating,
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
                        placeholder: "メモを入力…",
                        fontSize: 14,
                        lineSpacing: 4.5
                    )
                    .onChange(of: localBody) { _, newVal in
                        guard didLoadInitial else { return }
                        store.updateNote(noteID) { $0.body = newVal }
                    }
                    .padding(.horizontal, 17)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()
                        .opacity(colorScheme == .dark ? 0.25 : 0.45)

                    // Clean bottom action bar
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
                            helpText: "メモを削除",
                            isDestructive: true,
                            size: 28,
                            iconSize: 12.5
                        ) {
                            store.deleteNote(id: noteID)
                            onClose()
                        }

                        Spacer()

                        Text(NoteTimestampFormatter.editorLabel(for: note.updatedAt))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.trailing, 8)

                        Button("完了") {
                            onClose()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .frame(width: 540, height: 420)
                .background(note.color.cardBackground(for: colorScheme))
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
                .background {
                    // Escape dismisses cleanly like Google Keep
                    Button("") { onClose() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                }
            } else {
                // Auto-dismiss safely if the note was deleted externally
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear { onClose() }
            }
        }
    }
}
