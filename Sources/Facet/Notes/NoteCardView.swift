import SwiftUI
import FacetCore

struct NoteCardActions {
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
}

// MARK: - Dynamic-Height Note Card (Google Keep Visual Fidelity)

struct NoteCardView: View {
    let note: NoteItem
    let availableLabels: [String]
    let isListLayout: Bool
    let actions: NoteCardActions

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

                if !note.isTrashed && (note.isPinned || showControls) {
                    NoteIconButton(
                        systemName: note.isPinned ? "pin.fill" : "pin",
                        helpText: note.isPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: note.isPinned,
                        activeColor: NoteColor.pinAccent,
                        size: 24,
                        iconSize: 11.5
                    ) {
                        actions.onTogglePin()
                    }
                    .offset(x: 4, y: -4)
                    .transition(.opacity)
                }
            }

            if !note.labels.isEmpty || note.isFloating {
                FlowTagLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                    if note.isFloating && !note.isTrashed {
                        HStack(spacing: 3) {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 9, weight: .semibold))
                            Text("付箋中")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(NoteColor.pinAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NoteColor.pinAccent.opacity(0.14), in: Capsule())
                    }

                    ForEach(note.labels, id: \.self) { label in
                        NoteLabelChip(
                            name: label,
                            onTap: { actions.onTapLabel(label) },
                            onRemove: note.isTrashed ? nil : { actions.onRemoveLabel(label) }
                        )
                    }
                }
                .padding(.top, 2)
            }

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
            actions.onOpen()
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
                        actions.onSelectColor(color)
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
                        onToggle: actions.onToggleLabel,
                        onCreateAndAdd: actions.onCreateAndAddLabel
                    )
                }

                NoteIconButton(
                    systemName: note.isArchived ? "tray.and.arrow.up" : "archivebox",
                    helpText: note.isArchived ? "アーカイブを解除" : "アーカイブ",
                    size: 25,
                    iconSize: 11
                ) {
                    actions.onToggleArchive()
                }

                NoteIconButton(
                    systemName: note.isFloating ? "macwindow.on.rectangle" : "rectangle.badge.plus",
                    helpText: note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる",
                    isActive: note.isFloating,
                    activeColor: NoteColor.pinAccent,
                    size: 25,
                    iconSize: 11
                ) {
                    actions.onToggleFloat()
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
                    actions.onMoveToTrash()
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
                actions.onRestoreFromTrash()
            }

            NoteIconButton(
                systemName: "trash.slash",
                helpText: "完全に削除",
                isDestructive: true,
                size: 25,
                iconSize: 11
            ) {
                actions.onDeletePermanently()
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
                actions.onRestoreFromTrash()
            } label: {
                Label("復元", systemImage: "arrow.uturn.backward")
            }
            Button(role: .destructive) {
                actions.onDeletePermanently()
            } label: {
                Label("完全に削除", systemImage: "trash.slash")
            }
        } else {
            Button {
                actions.onOpen()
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
                actions.onTogglePin()
            } label: {
                Label(note.isPinned ? "ピン留めを解除" : "ピン留め", systemImage: note.isPinned ? "pin.slash" : "pin")
            }
            Button {
                actions.onToggleArchive()
            } label: {
                Label(note.isArchived ? "アーカイブを解除" : "アーカイブ", systemImage: note.isArchived ? "tray.and.arrow.up" : "archivebox")
            }
            Button {
                actions.onToggleFloat()
            } label: {
                Label(note.isFloating ? "デスクトップ付箋を閉じる" : "付箋として浮かせる", systemImage: "macwindow.on.rectangle")
            }

            Menu {
                ForEach(NoteColor.allCases) { color in
                    Button {
                        actions.onSelectColor(color)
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
                            actions.onToggleLabel(label)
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
                actions.onDuplicate()
            } label: {
                Label("複製", systemImage: "plus.square.on.square")
            }

            Divider()

            Button(role: .destructive) {
                actions.onMoveToTrash()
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
