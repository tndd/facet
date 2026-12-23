import SwiftUI
import FacetCore

/// Self-contained Google Keep-style composer card.
/// Keeping draft `@State` inside this view prevents every keystroke from re-evaluating
/// the parent `NotesBoardView` or re-partitioning the note grid.
struct NoteComposerView: View {
    @ObservedObject var store: NoteStore
    let scope: NotesBoardScope
    let focusTrigger: Int
    let commitTrigger: Int

    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftColor: NoteColor = .neutral
    @State private var draftLabels: [String] = []
    @State private var draftPinned: Bool = false
    @State private var draftFloating: Bool = false
    @State private var isExpanded: Bool = false
    @State private var showColors: Bool = false
    @State private var showLabels: Bool = false

    @FocusState private var focusedField: ComposerField?
    @Environment(\.colorScheme) private var colorScheme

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
                HStack(alignment: .center, spacing: 8) {
                    TextField("タイトル", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .semibold))
                        .focused($focusedField, equals: .title)

                    NoteIconButton(
                        systemName: draftPinned ? "pin.fill" : "pin",
                        helpText: draftPinned ? "ピン留めを解除" : "ピン留め",
                        isActive: draftPinned,
                        activeColor: NoteColor.pinAccent,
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
                    isExpanded ? "メモを入力…（#タグ でラベル追加）" : "メモを入力…",
                    text: $draftBody,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineSpacing(4)
                .lineLimit(isExpanded ? 3...12 : 1...1)
                .focused($focusedField, equals: .body)
                .padding(.vertical, isExpanded ? 4 : 11)

                if !isExpanded {
                    HStack(spacing: 4) {
                        NoteIconButton(
                            systemName: "rectangle.badge.plus",
                            helpText: "デスクトップ付箋として新規作成",
                            size: 28,
                            iconSize: 13
                        ) {
                            draftFloating = true
                            expandIfNeeded()
                            focusedField = .body
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            // Live `#tag` autocomplete strip while typing `#...`
            if isExpanded, let prefix = NoteTagParser.trailingTagPrefix(in: draftBody) {
                InlineHashtagSuggestionStrip(
                    prefix: prefix,
                    existingLabels: store.allLabels
                ) { chosen in
                    applyHashtagSuggestion(chosen)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }

            // Attached label chips in composer
            if isExpanded && !draftLabels.isEmpty {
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

            if isExpanded {
                HStack(spacing: 4) {
                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: draftColor != .neutral,
                        activeColor: draftColor.swatchColor,
                        size: 28,
                        iconSize: 12.5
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
                        size: 28,
                        iconSize: 12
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
                        size: 28,
                        iconSize: 12.5
                    ) {
                        draftFloating.toggle()
                    }

                    Spacer()

                    Button("閉じる") {
                        collapseAndCommit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())

                    Button {
                        commitDraft()
                        reset(collapse: true)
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
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
