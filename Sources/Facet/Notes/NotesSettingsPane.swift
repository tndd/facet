import AppKit
import SwiftUI
import FacetCore

// MARK: - Notes Settings Pane (embedded in Facet Settings)

struct NotesSettingsPane: View {
    @ObservedObject var store: NoteStore
    let onOpenBoard: () -> Void

    @State private var showClearConfirm = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.00, green: 0.82, blue: 0.22),
                                        Color(red: 0.94, green: 0.65, blue: 0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 34, height: 34)
                            .shadow(color: Color.orange.opacity(0.22), radius: 2, y: 1)
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                    }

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
