import SwiftUI
import FacetCore

// MARK: - Note Editor Layout Metrics

struct NoteEditorLayoutMetrics {
    /// Physical baseline multiplier for UI chrome (`1.0` = 100%, slightly tighter than the previous `1.2`).
    static let baseUIScale: CGFloat = 1.08

    let uiScale: Double
    let bodyFontSizePx: Double

    init(uiScale: Double = NotesConfig.defaultDetailUIScale, bodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx) {
        self.uiScale = NotesConfig.clampDetailUIScale(uiScale)
        self.bodyFontSizePx = NotesConfig.clampBodyFontSizePx(bodyFontSizePx)
    }

    var scale: CGFloat { CGFloat(uiScale) * Self.baseUIScale }
    /// Relative text scale derived from the configured body font size in px (`14px` reference = `1.0x`, default `16px` = `1.14x`).
    var textScale: CGFloat { CGFloat(bodyFontSizePx / NotesConfig.typographyReferencePx) }
    var sheetWidth: CGFloat { round(580 * scale) }
    var sheetHeight: CGFloat { round(460 * scale) }
    var titleFontSize: CGFloat { round(18 * textScale * 2) / 2 }
    var bodyFontSize: CGFloat { CGFloat(bodyFontSizePx) }
    var bodyLineSpacing: CGFloat { round(4.5 * textScale * 2) / 2 }
    var timestampFontSize: CGFloat { round(11 * textScale * 2) / 2 }
    var iconButtonSize: CGFloat { round(28 * scale) }
    var headerIconSize: CGFloat { round(13 * scale * 2) / 2 }
    var actionIconSize: CGFloat { round(12.5 * scale * 2) / 2 }
    var headerHorizontalPadding: CGFloat { round(22 * scale) }
    var headerTopPadding: CGFloat { round(20 * scale) }
    var headerBottomPadding: CGFloat { round(10 * scale) }
    var bodyHorizontalPadding: CGFloat { round(17 * scale) }
    var footerHorizontalPadding: CGFloat { round(16 * scale) }
    var footerVerticalPadding: CGFloat { round(10 * scale) }
    var chipHorizontalPadding: CGFloat { round(20 * scale) }
    var doneButtonControlSize: ControlSize { scale >= 1.1 ? .regular : .small }
}

// MARK: - Spacious Google Keep-Style Modal Note Editor

struct NoteEditorSheet: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus
    var overrideWidth: CGFloat? = nil
    var overrideHeight: CGFloat? = nil
    let onJumpToLabel: (String) -> Void
    let onClose: () -> Void
    var onCloseWithoutReturn: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var localTitle: String = ""
    @State private var localBody: String = ""
    @State private var didLoadInitial: Bool = false
    @State private var showColorPopover: Bool = false
    @State private var showLabelPopover: Bool = false
    @State private var justCopied: Bool = false
    @FocusState private var titleFocused: Bool

    private var metrics: NoteEditorLayoutMetrics {
        NoteEditorLayoutMetrics(uiScale: commandBus.detailUIScale, bodyFontSizePx: commandBus.bodyFontSizePx)
    }

    var body: some View {
        let m = metrics
        Group {
            if let note = store.note(id: noteID) {
                VStack(alignment: .leading, spacing: 0) {
                    // Header: Borderless title + pin/float toggles
                    HStack(alignment: .top, spacing: round(10 * m.scale)) {
                        TextField("タイトル", text: $localTitle, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: m.titleFontSize, weight: .bold))
                            .lineLimit(1...3)
                            .focused($titleFocused)
                            .onChange(of: localTitle) { _, newVal in
                                guard didLoadInitial else { return }
                                store.updateNote(noteID) { $0.title = newVal }
                            }

                        HStack(spacing: round(4 * m.scale)) {
                            NoteIconButton(
                                systemName: note.isPinned ? "pin.fill" : "pin",
                                helpText: note.isPinned ? "ピン留めを解除" : "ピン留め",
                                isActive: note.isPinned,
                                activeColor: NoteColor.pinAccent,
                                size: m.iconButtonSize,
                                iconSize: m.headerIconSize
                            ) {
                                store.togglePin(id: noteID)
                            }

                            NoteIconButton(
                                systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                                helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                                isActive: note.isFloating,
                                activeColor: NoteColor.pinAccent,
                                size: m.iconButtonSize,
                                iconSize: m.headerIconSize
                            ) {
                                store.toggleFloating(id: noteID)
                            }
                        }
                    }
                    .padding(.horizontal, m.headerHorizontalPadding)
                    .padding(.top, m.headerTopPadding)
                    .padding(.bottom, m.headerBottomPadding)

                    // Main editor area with placeholder
                    PlaceholderTextEditor(
                        text: $localBody,
                        placeholder: "メモを入力…（#タグ でラベル追加）",
                        fontSize: m.bodyFontSize,
                        lineSpacing: m.bodyLineSpacing
                    )
                    .onChange(of: localBody) { _, newVal in
                        guard didLoadInitial else { return }
                        store.updateNote(noteID) { $0.body = newVal }
                    }
                    .padding(.horizontal, m.bodyHorizontalPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Live `#tag` autocomplete strip while typing `#...`
                    if let prefix = NoteTagParser.trailingTagPrefix(in: localBody) {
                        InlineHashtagSuggestionStrip(
                            prefix: prefix,
                            existingLabels: store.allLabels,
                            scale: m.scale,
                            fontScale: m.textScale
                        ) { chosen in
                            localBody = NoteTagParser.strippingTrailingTagPrefix(from: localBody)
                            store.addLabel(chosen, to: noteID)
                        }
                        .padding(.horizontal, m.chipHorizontalPadding)
                        .padding(.bottom, round(8 * m.scale))
                    }

                    // Label chips inside editor
                    if !note.labels.isEmpty {
                        FlowTagLayout(
                            horizontalSpacing: round(6 * m.scale),
                            verticalSpacing: round(5 * m.scale)
                        ) {
                            ForEach(note.labels, id: \.self) { label in
                                NoteLabelChip(
                                    name: label,
                                    scale: m.scale,
                                    fontScale: m.textScale,
                                    onTap: { onJumpToLabel(label) },
                                    onRemove: { store.removeLabel(label, from: noteID) }
                                )
                            }
                        }
                        .padding(.horizontal, m.chipHorizontalPadding)
                        .padding(.bottom, round(12 * m.scale))
                    }

                    Divider()
                        .opacity(colorScheme == .dark ? 0.25 : 0.45)

                    // Bottom action bar
                    HStack(spacing: round(4 * m.scale)) {
                        NoteIconButton(
                            systemName: "paintpalette",
                            helpText: "背景色を変更",
                            isActive: showColorPopover || note.color != .neutral,
                            activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                            size: m.iconButtonSize,
                            iconSize: m.headerIconSize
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
                            size: m.iconButtonSize,
                            iconSize: m.actionIconSize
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
                            size: m.iconButtonSize,
                            iconSize: m.actionIconSize
                        ) {
                            store.syncInlineHashtags(for: noteID)
                            store.toggleArchive(id: noteID)
                            (onCloseWithoutReturn ?? onClose)()
                        }

                        NoteIconButton(
                            systemName: justCopied ? "checkmark" : "doc.on.doc",
                            helpText: "テキストをコピー",
                            isActive: justCopied,
                            activeColor: .green,
                            size: m.iconButtonSize,
                            iconSize: m.actionIconSize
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
                            size: m.iconButtonSize,
                            iconSize: m.actionIconSize
                        ) {
                            store.moveToTrash(id: noteID)
                            (onCloseWithoutReturn ?? onClose)()
                        }

                        Spacer()

                        Text(NoteTimestampFormatter.editorLabel(for: note.updatedAt))
                            .font(.system(size: m.timestampFontSize))
                            .foregroundStyle(.tertiary)
                            .padding(.trailing, round(8 * m.scale))

                        Button("完了") {
                            finishAndClose()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(m.doneButtonControlSize)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.horizontal, m.footerHorizontalPadding)
                    .padding(.vertical, m.footerVerticalPadding)
                }
                .frame(width: overrideWidth ?? m.sheetWidth, height: overrideHeight ?? m.sheetHeight)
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
                .onChange(of: note.isTrashed) { _, trashed in
                    if trashed {
                        (onCloseWithoutReturn ?? onClose)()
                    }
                }
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear { (onCloseWithoutReturn ?? onClose)() }
            }
        }
    }

    private func finishAndClose() {
        store.syncInlineHashtags(for: noteID)
        onClose()
    }
}

// MARK: - Lightweight Static Editor Preview (for 120fps GPU Zoom Transition)

/// Pure SwiftUI replica of `NoteEditorSheet` without AppKit `NSTextView` (`TextEditor`) or popovers.
/// Rasterized into a single Metal texture via `.drawingGroup()` during the 140–190ms zoom animation
/// so opening and closing cards runs purely on the GPU with zero main-thread layout or text-engine stalls.
struct NoteEditorStaticPreview: View {
    let note: NoteItem
    let metrics: NoteEditorLayoutMetrics
    let width: CGFloat
    let height: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let m = metrics
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: round(10 * m.scale)) {
                Text(note.title.isEmpty ? "タイトル" : note.title)
                    .font(.system(size: m.titleFontSize, weight: .bold))
                    .foregroundStyle(note.title.isEmpty ? Color.secondary.opacity(0.45) : .primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: round(4 * m.scale)) {
                    staticIcon(
                        note.isPinned ? "pin.fill" : "pin",
                        active: note.isPinned,
                        size: m.iconButtonSize,
                        iconSize: m.headerIconSize
                    )
                    staticIcon(
                        note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                        active: note.isFloating,
                        size: m.iconButtonSize,
                        iconSize: m.headerIconSize
                    )
                }
            }
            .padding(.horizontal, m.headerHorizontalPadding)
            .padding(.top, m.headerTopPadding)
            .padding(.bottom, m.headerBottomPadding)

            Text(note.body.isEmpty ? "メモを入力…（#タグ でラベル追加）" : note.body)
                .font(.system(size: m.bodyFontSize))
                .lineSpacing(m.bodyLineSpacing)
                .foregroundStyle(note.body.isEmpty ? Color.secondary.opacity(0.45) : .primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 1)
                .padding(.leading, 5)
                .padding(.horizontal, m.bodyHorizontalPadding)
                .clipped()

            if !note.labels.isEmpty {
                FlowTagLayout(
                    horizontalSpacing: round(6 * m.scale),
                    verticalSpacing: round(5 * m.scale)
                ) {
                    ForEach(note.labels, id: \.self) { label in
                        NoteLabelChip(
                            name: label,
                            scale: m.scale,
                            fontScale: m.textScale
                        )
                    }
                }
                .padding(.horizontal, m.chipHorizontalPadding)
                .padding(.bottom, round(12 * m.scale))
            }

            Divider()
                .opacity(colorScheme == .dark ? 0.25 : 0.45)

            HStack(spacing: round(4 * m.scale)) {
                staticIcon(
                    "paintpalette",
                    active: note.color != .neutral,
                    activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                    size: m.iconButtonSize,
                    iconSize: m.headerIconSize
                )
                staticIcon("tag", active: !note.labels.isEmpty, size: m.iconButtonSize, iconSize: m.actionIconSize)
                staticIcon(note.isArchived ? "tray.and.arrow.up" : "archivebox", active: false, size: m.iconButtonSize, iconSize: m.actionIconSize)
                staticIcon("doc.on.doc", active: false, size: m.iconButtonSize, iconSize: m.actionIconSize)
                staticIcon("trash", active: false, size: m.iconButtonSize, iconSize: m.actionIconSize)

                Spacer()

                Text(NoteTimestampFormatter.editorLabel(for: note.updatedAt))
                    .font(.system(size: m.timestampFontSize))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, round(8 * m.scale))

                Text("完了")
                    .font(.system(size: m.doneButtonControlSize == .regular ? 13 : 11.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, m.doneButtonControlSize == .regular ? 12 : 9)
                    .padding(.vertical, m.doneButtonControlSize == .regular ? 4 : 3)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, m.footerHorizontalPadding)
            .padding(.vertical, m.footerVerticalPadding)
        }
        .frame(width: width, height: height)
        .background(note.color.cardBackground(for: colorScheme))
    }

    private func staticIcon(
        _ systemName: String,
        active: Bool,
        activeColor: Color = NoteColor.pinAccent,
        size: CGFloat,
        iconSize: CGFloat
    ) -> some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? activeColor : .secondary)
            .frame(width: size, height: size)
    }
}
