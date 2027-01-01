import AppKit
import SwiftUI

/// メモの読み込み・保存に問題があるときの説明と対処。
struct NotesStorageBanner: View {
    @ObservedObject var store: NoteStore

    var body: some View {
        if store.readBlocked {
            banner("メモを読み込めません。原本を保護中です。") {
                Button("再試行") { store.retry() }
            }
        } else if let conflict = store.conflict {
            banner(
                "メモのファイルがほかで変更されたため、保存を止めています。",
                detail: conflict.externalIsReadable
                    ? "使うほうを選んでください。もう一方は別のファイルに残します。"
                    : "変更後のファイルはメモとして読めません。この画面の内容で保存すると、元のファイルは別名で残します。"
            ) {
                if conflict.externalIsReadable {
                    Button("変更された内容を読み込む") { store.resolveConflictAdoptingExternal() }
                }
                Button("この画面の内容で保存") { store.resolveConflictKeepingCurrent() }
            }
        } else if store.saveFailed {
            banner("メモを保存できません。変更は未保存です。") {
                Button("再試行") { store.retry() }
            }
        } else if let file = store.setAsideFile {
            banner("選ばなかった内容を別のファイルに残しました。", detail: file.lastPathComponent) {
                Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                Button("閉じる") { store.dismissSetAsideFile() }
            }
        } else if store.recovered {
            banner("前回の保存内容から復旧しました。") { EmptyView() }
        }
    }

    private func banner(_ message: String, detail: String? = nil, @ViewBuilder actions: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions()
        }
        .padding(10)
        .background(.orange.opacity(0.15))
    }
}
