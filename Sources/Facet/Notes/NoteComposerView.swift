import SwiftUI
import FacetCore

/// Self-contained Google Keep-style composer card.
/// Keeping draft `@State` inside this view prevents every keystroke from re-evaluating
/// the parent `NotesBoardView` or re-partitioning the note grid.
struct NoteComposerView: View {
    @ObservedObject var store: NoteStore
    let scope: NotesBoardScope
    @Binding var isExpanded: Bool
    let focusTrigger: Int
    let commitTrigger: Int

    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftColor: NoteColor = .neutral
    @State private var draftLabels: [String] = []
    @State private var draftPinned: Bool = false
    @State private var draftFloating: Bool = false
    @State private var showColors: Bool = false
    @State private var showLabels: Bool = false

    @FocusState private var focusedField: ComposerField?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.notesUIScale) private var s
    @Environment(\.notesFontScale) private var fs

    private enum ComposerField: Hashable {
        case title
        case body
    }

    private var scopeLabel: String? {
        if case .label(let name) = scope { return name }
        return nil
    }

    private var scopeColor: NoteColor? {
        if case .color(let color) = scope { return color }
        return nil
    }

    private var isDraftEmpty: Bool {
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                HStack(alignment: .center, spacing: nscaled(8, by: s)) {
                    TextField("タイトル", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: nfont(15, by: fs), weight: .semibold))
                        .focused($focusedField, equals: .title)

                    NoteIconButton(
                        systemName: draftPinned ? "pin.fill" : "pin",
                        helpText: draftPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: draftPinned,
                        activeColor: NoteColor.pinAccent,
                        size: nscaled(26, by: s),
                        iconSize: nfont(12, by: s)
                    ) {
                        draftPinned.toggle()
                    }
                }
                .padding(.horizontal, nscaled(16, by: s))
                .padding(.top, nscaled(14, by: s))
                .padding(.bottom, nscaled(6, by: s))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(alignment: .center, spacing: nscaled(10, by: s)) {
                TextField(
                    isExpanded ? "メモを入力…（#タグ でラベル追加）" : "メモを入力…",
                    text: $draftBody,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: nfont(13.5, by: fs)))
                .lineSpacing(nfont(4, by: fs))
                .lineLimit(isExpanded ? 3...12 : 1...1)
                .focused($focusedField, equals: .body)
                .padding(.vertical, isExpanded ? nscaled(4, by: s) : nscaled(11, by: s))

                if !isExpanded {
                    HStack(spacing: nscaled(4, by: s)) {
                        NoteIconButton(
                            systemName: "rectangle.badge.plus",
                            helpText: "デスクトップ付箋として新規作成",
                            size: nscaled(28, by: s),
                            iconSize: nfont(13, by: s)
                        ) {
                            draftFloating = true
                            expandIfNeeded()
                            focusedField = .body
                        }
                    }
                }
            }
            .padding(.horizontal, nscaled(16, by: s))

            // Live `#tag` autocomplete strip while typing `#...`
            if isExpanded, let prefix = NoteTagParser.trailingTagPrefix(in: draftBody) {
                InlineHashtagSuggestionStrip(
                    prefix: prefix,
                    existingLabels: store.allLabels,
                    scale: s,
                    fontScale: fs
                ) { chosen in
                    applyHashtagSuggestion(chosen)
                }
                .padding(.horizontal, nscaled(14, by: s))
                .padding(.top, nscaled(6, by: s))
            }

            // Attached label chips in composer
            if isExpanded && !draftLabels.isEmpty {
                FlowTagLayout(horizontalSpacing: nscaled(6, by: s), verticalSpacing: nscaled(5, by: s)) {
                    ForEach(draftLabels, id: \.self) { label in
                        NoteLabelChip(name: label, scale: s, fontScale: fs, onRemove: {
                            draftLabels.removeAll { $0.caseInsensitiveCompare(label) == .orderedSame }
                        })
                    }
                }
                .padding(.horizontal, nscaled(16, by: s))
                .padding(.top, nscaled(8, by: s))
            }

            if isExpanded {
                HStack(spacing: nscaled(4, by: s)) {
                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: draftColor != .neutral,
                        activeColor: draftColor.swatchColor,
                        size: nscaled(28, by: s),
                        iconSize: nfont(12.5, by: s)
                    ) {
                        showColors.toggle()
                    }
                    .popover(isPresented: $showColors, arrowEdge: .bottom) {
                        NoteColorPickerPopover(selectedColor: draftColor) { color in
                            draftColor = color
                            showColors = false
                        }
                    }

                    NoteIconButton(
                        systemName: "tag",
                        helpText: "ラベルを追加",
                        isActive: !draftLabels.isEmpty || showLabels,
                        size: nscaled(28, by: s),
                        iconSize: nfont(12, by: s)
                    ) {
                        showLabels.toggle()
                    }
                    .popover(isPresented: $showLabels, arrowEdge: .bottom) {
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
                        size: nscaled(28, by: s),
                        iconSize: nfont(12.5, by: s)
                    ) {
                        draftFloating.toggle()
                    }

                    Spacer()

                    Button("閉じる") {
                        collapseAndCommit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: nfont(12.5, by: fs), weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, nscaled(10, by: s))
                    .padding(.vertical, nscaled(5, by: s))
                    .contentShape(Rectangle())

                    Button {
                        commitDraft()
                        reset(collapse: true)
                    } label: {
                        Text("追加")
                            .font(.system(size: nfont(12.5, by: fs), weight: .semibold))
                            .padding(.horizontal, nscaled(12, by: s))
                            .padding(.vertical, nscaled(5, by: s))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(s >= 1.1 ? .regular : .small)
                    .disabled(isDraftEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(.horizontal, nscaled(12, by: s))
                .padding(.top, nscaled(8, by: s))
                .padding(.bottom, nscaled(10, by: s))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: nscaled(560, by: s))
        .background(
            RoundedRectangle(cornerRadius: nscaled(10, by: s), style: .continuous)
                .fill(draftColor.cardBackground(for: colorScheme))
        )
        .clipShape(RoundedRectangle(cornerRadius: nscaled(10, by: s), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: nscaled(10, by: s), style: .continuous)
                .strokeBorder(
                    draftColor.cardBorder(for: colorScheme, isHovered: isExpanded),
                    lineWidth: isExpanded ? 1.0 : 0.9
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? (isExpanded ? 0.42 : 0.28) : (isExpanded ? 0.11 : 0.06)),
            radius: isExpanded ? 14 : 6,
            x: 0,
            y: isExpanded ? 5 : 2
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isExpanded)
        .contentShape(RoundedRectangle(cornerRadius: nscaled(10, by: s), style: .continuous))
        .onTapGesture {
            if !isExpanded {
                expandIfNeeded()
                focusedField = .body
            }
        }
        .onChange(of: focusedField) { _, newField in
            if newField == .body || newField == .title {
                expandIfNeeded()
            }
        }
        .onChange(of: scope) { _, newScope in
            if !isExpanded {
                seedDefaults(for: newScope)
            }
        }
        .onChange(of: focusTrigger) { _, _ in
            expandIfNeeded()
            DispatchQueue.main.async {
                focusedField = .body
            }
        }
        .onChange(of: commitTrigger) { _, _ in
            if isExpanded {
                collapseAndCommit()
            }
        }
    }

    private func seedDefaults(for targetScope: NotesBoardScope) {
        switch targetScope {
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

    private func expandIfNeeded() {
        guard !isExpanded else { return }
        if let lbl = scopeLabel {
            addDraftLabel(lbl)
        }
        if let col = scopeColor {
            draftColor = col
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = true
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

    private func applyHashtagSuggestion(_ label: String) {
        draftBody = NoteTagParser.strippingTrailingTagPrefix(from: draftBody)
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

    private func collapseAndCommit() {
        commitDraft()
        reset(collapse: true)
    }

    private func reset(collapse: Bool) {
        draftTitle = ""
        draftBody = ""
        draftColor = scopeColor ?? .neutral
        draftLabels = scopeLabel.map { [$0] } ?? []
        draftPinned = false
        draftFloating = false
        showColors = false
        showLabels = false
        if collapse {
            focusedField = nil
            withAnimation(.spring(response: 0.22, dampingFraction: 0.90)) {
                isExpanded = false
            }
        }
    }
}
