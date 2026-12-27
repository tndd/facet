import AppKit
import SwiftUI
import FacetCore

// MARK: - Notes Settings Pane (embedded in Facet Settings)

struct NotesSettingsPane: View {
    @ObservedObject var store: NoteStore
    @Binding var detailUIScale: Double
    @Binding var bodyFontSizePx: Double
    @Binding var quickNotePrefixes: [String]
    let onOpenBoard: () -> Void

    @State private var showClearConfirm = false
    @State private var newPrefixInput: String = ""
    @State private var prefixErrorMessage: String? = nil

    private var uiScalePercent: Int {
        Int((detailUIScale * 100.0).rounded())
    }

    private var bodyFontPxInt: Int {
        Int(bodyFontSizePx.rounded())
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    KeepLightbulbEmblem(size: 34, iconSize: 16, cornerRadius: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("メモボード")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(summaryText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("ボードを開く") {
                        onOpenBoard()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.vertical, 3)
            } header: {
                Text("メモ")
            } footer: {
                Text("メモボードは独立したウィンドウで開きます。ランチャーで「note」または「keep」と入力するか、メニューバー右クリックからもすぐに開けます。")
            }

            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("UI の表示倍率")
                            .font(.system(size: 13))
                        Text("⌘＋ / ⌘− で 5% 刻み（75%〜140%）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if uiScalePercent != 100 {
                        Button("標準 (100%)") {
                            detailUIScale = NotesConfig.defaultDetailUIScale
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }

                    stepAdjuster(
                        valueLabel: "\(uiScalePercent)%",
                        canDecrement: uiScalePercent > Int((NotesConfig.minDetailUIScale * 100).rounded()),
                        canIncrement: uiScalePercent < Int((NotesConfig.maxDetailUIScale * 100).rounded()),
                        decrementHelp: "5% 縮小",
                        incrementHelp: "5% 拡大",
                        onDecrement: {
                            detailUIScale = NotesConfig.steppedDetailUIScale(
                                from: detailUIScale,
                                deltaPercent: -NotesConfig.detailUIScaleStepPercent
                            )
                        },
                        onIncrement: {
                            detailUIScale = NotesConfig.steppedDetailUIScale(
                                from: detailUIScale,
                                deltaPercent: NotesConfig.detailUIScaleStepPercent
                            )
                        }
                    )
                }
                .padding(.vertical, 2)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("フォントサイズ（本文）")
                            .font(.system(size: 13))
                        Text("1 px 刻み（10〜24 px）・タイトルやラベルも比率連動")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if bodyFontPxInt != Int(NotesConfig.defaultBodyFontSizePx) {
                        Button("標準 (\(Int(NotesConfig.defaultBodyFontSizePx)) px)") {
                            bodyFontSizePx = NotesConfig.defaultBodyFontSizePx
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }

                    stepAdjuster(
                        valueLabel: "\(bodyFontPxInt) px",
                        canDecrement: bodyFontPxInt > Int(NotesConfig.minBodyFontSizePx),
                        canIncrement: bodyFontPxInt < Int(NotesConfig.maxBodyFontSizePx),
                        decrementHelp: "1 px 小さくする",
                        incrementHelp: "1 px 大きくする",
                        onDecrement: {
                            bodyFontSizePx = NotesConfig.steppedBodyFontSizePx(from: bodyFontSizePx, deltaPx: -1)
                        },
                        onIncrement: {
                            bodyFontSizePx = NotesConfig.steppedBodyFontSizePx(from: bodyFontSizePx, deltaPx: 1)
                        }
                    )
                }
                .padding(.vertical, 2)
            } header: {
                Text("表示")
            } footer: {
                Text("メモボード全体と詳細編集画面の UI（余白・ボタン・アイコン・カード幅）と本文フォントサイズ（px）を個別に調整できます。変更は開いているメモボードへ即座に反映されます。")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("クイックメモ（ランチャー）")
                                .font(.system(size: 13))
                            Text("いずれかのキー + Space でメモ入力を開始（#タグ対応）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if quickNotePrefixes != NotesConfig.defaultQuickNotePrefixes {
                            Button("標準に戻す (k / n / m)") {
                                quickNotePrefixes = NotesConfig.defaultQuickNotePrefixes
                                prefixErrorMessage = nil
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }

                    if quickNotePrefixes.isEmpty {
                        Text("ショートカットが未設定です。下から追加するとランチャーからクイックメモを起動できます。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        FlowTagLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            ForEach(quickNotePrefixes, id: \.self) { prefix in
                                quickNotePrefixChip(prefix)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("ショートカットを追加（例: q, memo）", text: $newPrefixInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .frame(maxWidth: 220)
                            .onSubmit {
                                addQuickNotePrefix()
                            }
                            .onChange(of: newPrefixInput) { _, _ in
                                if prefixErrorMessage != nil {
                                    prefixErrorMessage = nil
                                }
                            }

                        Button("追加") {
                            addQuickNotePrefix()
                        }
                        .controlSize(.small)
                        .disabled(newPrefixInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()
                    }

                    if let err = prefixErrorMessage {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 11))
                            Text(err)
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 3)

                LabeledContent("保存して閉じる") {
                    KeycapView(label: "↩", minWidth: 32)
                }
                LabeledContent("メモ内で改行") {
                    HStack(spacing: 5) {
                        KeycapView(label: "⌘↩", minWidth: 38)
                        Text("/")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        KeycapView(label: "⇧↩", minWidth: 38)
                    }
                }
                LabeledContent("ボードを開く") {
                    HStack(spacing: 5) {
                        KeycapView(label: "keep", minWidth: 44)
                        Text("/")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        KeycapView(label: "note", minWidth: 44)
                    }
                }
                LabeledContent("ボード内ショートカット") {
                    HStack(spacing: 6) {
                        KeycapView(label: "⌘N", minWidth: 34)
                        Text("新規")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        KeycapView(label: "⌘F", minWidth: 34)
                        Text("検索")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        KeycapView(label: "⌘\\", minWidth: 34)
                        Text("サイドバー")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("操作とショートカット")
            } footer: {
                Text(quickNoteShortcutsFooter)
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("保存ファイル")
                            .font(.system(size: 13))
                        Text(store.storageFileURL.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Finder で表示") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.storageFileURL])
                    }
                    .controlSize(.small)
                }

                HStack {
                    Text("すべてのメモを消去")
                        .font(.system(size: 13))
                    Spacer()
                    Button("消去…", role: .destructive) {
                        showClearConfirm = true
                    }
                    .controlSize(.small)
                    .disabled(store.notes.isEmpty && store.managedLabels.isEmpty)
                }
            } header: {
                Text("データ管理")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "すべてのメモとラベルを消去しますか？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("すべて消去", role: .destructive) {
                store.clearAll()
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func stepAdjuster(
        valueLabel: String,
        canDecrement: Bool,
        canIncrement: Bool,
        decrementHelp: String,
        incrementHelp: String,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: onDecrement) {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canDecrement)
            .foregroundStyle(canDecrement ? .primary : .tertiary)
            .help(decrementHelp)

            Divider()
                .frame(height: 14)
                .opacity(0.45)

            Text(valueLabel)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 52)
                .padding(.horizontal, 6)

            Divider()
                .frame(height: 14)
                .opacity(0.45)

            Button(action: onIncrement) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canIncrement)
            .foregroundStyle(canIncrement ? .primary : .tertiary)
            .help(incrementHelp)
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }

    private func quickNotePrefixChip(_ prefix: String) -> some View {
        HStack(spacing: 4) {
            KeycapView(label: prefix, minWidth: 26)

            Text("+ Space")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            Button {
                quickNotePrefixes.removeAll { $0 == prefix }
                prefixErrorMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("「\(prefix)」を削除")
        }
        .padding(.leading, 3)
        .padding(.trailing, 7)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
    }

    private func addQuickNotePrefix() {
        switch NotesConfig.validateQuickNotePrefix(newPrefixInput, existing: quickNotePrefixes) {
        case .success(let token):
            quickNotePrefixes.append(token)
            newPrefixInput = ""
            prefixErrorMessage = nil
        case .failure(let error):
            prefixErrorMessage = error.message
        }
    }

    private var quickNoteShortcutsFooter: String {
        if quickNotePrefixes.isEmpty {
            return "現在クイックメモ用のショートカットは未設定です。任意のキーを追加すると、ランチャーで「キー + Space」によりメモ入力モードへ切り替えられます。"
        }
        let examples = quickNotePrefixes.map { "「\($0) 」" }.joined(separator: "・")
        return "ランチャーで\(examples)と入力するとメモ入力モードに切り替わり、「#タグ」でラベル分類も同時に行えます。Return で即座に保存され、作業中のウィンドウを邪魔しません。"
    }

    private var summaryText: String {
        var parts = ["メモ \(store.activeNotesCount) 件"]
        if !store.allLabels.isEmpty {
            parts.append("ラベル \(store.allLabels.count) 件")
        }
        if store.archivedCount > 0 {
            parts.append("アーカイブ \(store.archivedCount) 件")
        }
        if !store.floatingNotes.isEmpty {
            parts.append("付箋 \(store.floatingNotes.count) 件")
        }
        return parts.joined(separator: " · ")
    }
}
