import AppKit
import SwiftUI
import FacetCore

extension NotesBoardView {
    // MARK: - Main Board Canvas

    func boardCanvas(partitioned: PartitionedNotes) -> some View {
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

    func undoToastBanner(_ toast: NoteUndoToast) -> some View {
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
