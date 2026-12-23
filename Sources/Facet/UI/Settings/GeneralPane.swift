import SwiftUI
import AppKit
import FacetCore

struct GeneralPane: View {
    @ObservedObject var state: AppState
    @State private var showResetConfirm = false

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           !build.isEmpty, build != "1" {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    FacetAppIconView(size: 64)
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Facet")
                                .font(.system(size: 18, weight: .semibold))
                            if state.isStaging {
                                Text("Staging Preview")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.indigo)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.indigo.opacity(0.14), in: Capsule())
                            }
                        }
                        Text("バージョン \(appVersion)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Text("macOS の入力・ウィンドウ・メニューバーをひとつに。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            Section {
                Toggle("ログイン時に自動で開く", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                .disabled(state.isStaging)
            } header: {
                Text("起動")
            } footer: {
                Text("常駐中に Alfred や Spotlight から「Facet」を起動すると、この設定ウィンドウが前面に表示されます。")
            }

            Section("設定の管理") {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("初期設定に戻す")
                            .font(.system(size: 13))
                        Text("キー割当やスクロール設定を既定値にリセットします")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("リセット…") {
                        showResetConfirm = true
                    }
                    .controlSize(.small)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.isStaging ? "ステージングプレビューを終了" : "Facet を終了")
                            .font(.system(size: 13))
                        Text(state.isStaging ? "本番の Facet には影響しません" : "収納中のメニューバーアイコンをすべて元の位置に戻して終了します")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("終了", role: .destructive) {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "すべての設定を初期値に戻しますか？",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("初期設定に戻す", role: .destructive) {
                state.config = AppConfig()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("カスタムのキー割当やマウススクロール設定が既定値にリセットされます。")
        }
    }
}
