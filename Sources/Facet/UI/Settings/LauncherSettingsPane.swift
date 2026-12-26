import SwiftUI
import FacetCore

struct LauncherSettingsPane: View {
    @ObservedObject var state: AppState
    @State private var showClearClipboardConfirm = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.15))
                            .frame(width: 34, height: 34)
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("クイックランチャー")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("アプリ起動・Spotlight ファイル検索・クリップボード履歴を省電力に統合")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("開く") {
                        state.toggleLauncher(mode: .all)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.vertical, 3)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("クリップボード履歴をプレビュー")
                            .font(.system(size: 13))
                        Text("現在の蓄積数：\(state.clipboardHistoryCount) 件")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("クリップボードを開く") {
                        state.toggleLauncher(mode: .clipboard)
                    }
                    .controlSize(.small)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("クイックターミナルをプレビュー")
                            .font(.system(size: 13))
                        Text("t + Space で変形する使い捨て Warp 風ターミナル")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("ターミナルを開く") {
                        state.toggleLauncher(mode: .terminal)
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("動作確認")
            } footer: {
                Text(launcherFooterText)
            }

            Section {
                Toggle("ランチャーを有効にする", isOn: $state.config.launcher.enabled)

                Picker("起動ショートカット", selection: $state.config.launcher.hotkey) {
                    ForEach(LauncherHotkey.allCases, id: \.self) { hk in
                        Text(hk.label).tag(hk)
                    }
                }
                .disabled(!state.config.launcher.enabled)

                if state.config.launcher.enabled && !state.launcherHotkeyConflicts.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                        Text("\(state.config.launcher.hotkey.label) は \(state.launcherHotkeyConflicts.joined(separator: "・")) のショートカットと競合しています。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(
                    "表示件数：\(state.config.launcher.maxVisibleResults) 件",
                    value: $state.config.launcher.maxVisibleResults,
                    in: 3...12,
                    step: 1
                )
                .disabled(!state.config.launcher.enabled)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("ウィンドウサイズ")
                        Spacer()
                        Text("\(Int((state.config.launcher.uiScale * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(state.config.launcher.uiScale - 1.0) > 0.01 {
                            Button("標準 (100%)") {
                                state.config.launcher.uiScale = 1.0
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $state.config.launcher.uiScale,
                        in: 0.75...1.4,
                        step: 0.05
                    )
                    .disabled(!state.config.launcher.enabled)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("横幅")
                        Spacer()
                        Text("\(Int((state.config.launcher.widthScale * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(state.config.launcher.widthScale - 1.0) > 0.01 {
                            Button("標準 (100%)") {
                                state.config.launcher.widthScale = 1.0
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $state.config.launcher.widthScale,
                        in: 0.7...1.5,
                        step: 0.05
                    )
                    .disabled(!state.config.launcher.enabled)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("背景ガラスの濃さ")
                        Spacer()
                        Text("\(Int((state.config.launcher.backdropOpacity * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(state.config.launcher.backdropOpacity - 0.45) > 0.01 {
                            Button("標準 (45%)") {
                                state.config.launcher.backdropOpacity = 0.45
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $state.config.launcher.backdropOpacity,
                        in: 0.0...0.85,
                        step: 0.05
                    )
                    .disabled(!state.config.launcher.enabled)
                }

                Toggle("開いた時に英字入力へ強制切替（閉じたら元に戻す）", isOn: $state.config.launcher.forceAsciiInputSource)
                    .disabled(!state.config.launcher.enabled)

                Toggle("システム設定の各項目も検索対象に含める", isOn: $state.config.launcher.includeSystemSettings)
                    .disabled(!state.config.launcher.enabled)
            } header: {
                Text("基本設定")
            } footer: {
                Text("インデックス済み：\(state.launcherIndexedAppCount) 件（kqueue 監視により待機時 CPU 0%・ファイル検索は入力時のみ Spotlight を非同期利用）。")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("横幅")
                        Spacer()
                        Text("\(Int(state.config.launcher.terminalWidth.rounded())) pt")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(state.config.launcher.terminalWidth - 820) > 1 {
                            Button("標準 (820 pt)") {
                                state.config.launcher.terminalWidth = 820
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $state.config.launcher.terminalWidth,
                        in: 540...1440,
                        step: 20
                    )
                    .disabled(!state.config.launcher.enabled)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("高さ")
                        Spacer()
                        Text("\(Int(state.config.launcher.terminalHeight.rounded())) pt")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(state.config.launcher.terminalHeight - 520) > 1 {
                            Button("標準 (520 pt)") {
                                state.config.launcher.terminalHeight = 520
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                    }
                    Slider(
                        value: $state.config.launcher.terminalHeight,
                        in: 320...960,
                        step: 20
                    )
                    .disabled(!state.config.launcher.enabled)
                }
            } header: {
                Text("クイックターミナル（t + Space）")
            } footer: {
                Text("t + Space でランチャーがアニメーション拡大して Warp 風ターミナルに変形します。vim / less 等のフルスクリーン対話アプリにも対応し、フォーカスが外れるとセッションは即時破棄されます。空行で Esc を押すと元のランチャーへ戻ります。")
            }

            Section {
                Toggle("クリップボード履歴を記録する", isOn: $state.config.launcher.clipboardEnabled)
                    .disabled(!state.config.launcher.enabled)

                Picker("履歴の直接起動ショートカット", selection: $state.config.launcher.clipboardHotkey) {
                    ForEach(ClipboardHotkey.allCases, id: \.self) { hk in
                        Text(hk.label).tag(hk)
                    }
                }
                .disabled(!state.config.launcher.enabled || !state.config.launcher.clipboardEnabled)

                Toggle("選択時に自動でペースト（⌘V）する", isOn: $state.config.launcher.autoPasteClipboard)
                    .disabled(!state.config.launcher.enabled || !state.config.launcher.clipboardEnabled)

                Stepper(
                    "最大保存件数：\(state.config.launcher.clipboardMaxItems) 件",
                    value: $state.config.launcher.clipboardMaxItems,
                    in: 20...200,
                    step: 10
                )
                .disabled(!state.config.launcher.enabled || !state.config.launcher.clipboardEnabled)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("履歴をすべて消去")
                            .font(.system(size: 13))
                        Text("パスワード管理アプリの秘匿項目は自動で記録対象から除外されます")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("消去…", role: .destructive) {
                        showClearClipboardConfirm = true
                    }
                    .controlSize(.small)
                    .disabled(state.clipboardHistoryCount == 0)
                }
            } header: {
                Text("クリップボード履歴")
            } footer: {
                Text("スリープ中は監視タイマーを完全停止し、ディスク保存もまとめて書き出すためバッテリーへの影響を最小限に抑えます。")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            state.refreshLauncherHotkeyConflicts()
        }
        .confirmationDialog(
            "クリップボード履歴をすべて消去しますか？",
            isPresented: $showClearClipboardConfirm,
            titleVisibility: .visible
        ) {
            Button("すべて消去", role: .destructive) {
                state.clearClipboardHistory()
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private var launcherFooterText: String {
        let base = "どのアプリを使っていても \(state.config.launcher.hotkey.label) でランチャーを起動できます。先頭に Space / f でドキュメント検索、cb でクリップボード"
        let prefixes = state.config.notes.quickNotePrefixes
        if prefixes.isEmpty {
            return "\(base)、t で使い捨てターミナルへ即切替できます。"
        }
        let notePart = prefixes.joined(separator: " / ")
        return "\(base)、\(notePart) でメモ、t で使い捨てターミナルへ即切替できます。"
    }
}
