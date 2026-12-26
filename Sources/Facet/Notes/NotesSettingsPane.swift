import AppKit
import SwiftUI
import FacetCore

// MARK: - Notes Settings Pane (embedded in Facet Settings)

struct NotesSettingsPane: View {
    @ObservedObject var store: NoteStore
    @Binding var detailUIScale: Double
    @Binding var fontScale: Double
    let onOpenBoard: () -> Void

    @State private var showClearConfirm = false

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
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("UI の表示倍率")
                        Spacer()
                        Text("\(Int((detailUIScale * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(detailUIScale - 1.0) > 0.01 {
                            Button("標準 (100%)") {
                                detailUIScale = 1.0
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $detailUIScale,
                        in: 0.75...1.4,
                        step: 0.05
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("フォントサイズ倍率")
                        Spacer()
                        Text("\(Int((fontScale * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(fontScale - 1.0) > 0.01 {
                            Button("標準 (100%)") {
                                fontScale = 1.0
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $fontScale,
                        in: 0.75...1.4,
                        step: 0.05
                    )
                }
            } header: {
                Text("表示")
            } footer: {
                Text("メモボード全体と詳細編集画面の UI（余白・ボタン・アイコン・カード幅）とフォントサイズを個別に調整できます。変更は開いているメモボードへ即座に反映されます。")
            }

            Section {
                LabeledContent("クイックメモ") {
                    HStack(spacing: 5) {
                        KeycapView(label: "k", minWidth: 26)
                        Text("+ Space で入力開始（#タグ対応）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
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
                Text("ランチャーで「k 」と入力するとメモ入力モードに切り替わり、「#タグ」でラベル分類も同時に行えます。Return で即座に保存され、作業中のウィンドウを邪魔しません。")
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
