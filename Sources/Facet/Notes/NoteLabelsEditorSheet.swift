import SwiftUI
import FacetCore

// MARK: - Edit Labels Modal (Keep Authentic "ラベルの編集")

struct NoteLabelsEditorSheet: View {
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
