import SwiftUI
import AppKit
import FacetCore
import ServiceManagement

struct OverviewSettingsPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var drawer: DrawerStore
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
            if !state.accessibilityTrusted {
                Section {
                    InlineAlertCard(
                        icon: "hand.raised.fill",
                        tint: .orange,
                        title: "アクセシビリティの許可が必要です",
                        message: "キー割当、ウィンドウ操作、スクロール制御、アイコン収納を有効にするにはシステム設定で許可してください。",
                        buttonTitle: "設定を開く…"
                    ) {
                        state.promptAccessibilityPermission()
                    }
                }
            }

            if let notice = state.recoveryNotice {
                Section {
                    InlineAlertCard(
                        icon: "externaldrive.badge.exclamationmark",
                        tint: .orange,
                        title: "読み込めないデータを退避しました",
                        message: notice.message,
                        buttonTitle: "確認した"
                    ) {
                        state.acknowledgeRecoveryNotice()
                    }
                    if !notice.files.isEmpty {
                        Button("退避先を Finder で表示") {
                            NSWorkspace.shared.activateFileViewerSelecting(notice.files)
                        }
                        .controlSize(.small)
                    }
                }
            }

            if !state.conflictingApps.isEmpty {
                Section {
                    InlineAlertCard(
                        icon: "exclamationmark.triangle.fill",
                        tint: .yellow,
                        title: "競合する常駐アプリが起動しています",
                        message: "\(state.conflictingApps.joined(separator: "・")) と同時起動すると、アイコン収納や入力制御が干渉する場合があります。",
                        buttonTitle: "終了する"
                    ) {
                        state.terminateConflictingApps()
                    }
                }
            }

            // Anti-Sleep Control
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                state.antiSleepState.isActive
                                    ? Color.green.opacity(0.16)
                                    : Color.secondary.opacity(0.12)
                            )
                            .frame(width: 30, height: 30)
                        ActionSymbol.mug(filled: state.antiSleepState.isActive).view(size: 21)
                            .foregroundStyle(state.antiSleepState.isActive ? .green : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("スリープ防止")
                                .font(.system(size: 13, weight: .medium))
                            if state.antiSleepState.isActive {
                                Text("保護中")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(antiSleepSubtitle)
                            .settingsCaption()
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { state.antiSleepState.enabled },
                        set: { state.setAntiSleepEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.vertical, SettingsStyle.rowInset)

                Toggle("起動時に自動でオンにする", isOn: $state.config.antiSleepOnLaunch)
            } header: {
                Text("スリープ防止")
            } footer: {
                Text(antiSleepExplanation)
            }

            // Quick Controls (Daily Toggles)
            Section("クイック操作") {
                HStack(spacing: 12) {
                    quickIconBadge(symbol: "arrow.up.arrow.down", tint: .blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("外付けマウスの縦スクロールを反転")
                            .font(.system(size: 13))
                        Text("トラックパッドのナチュラルな方向は維持します")
                            .settingsCaption()
                    }
                    Spacer()
                    Toggle("", isOn: $state.config.scroll.reverseMouseVertical)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.vertical, 1)

                HStack(spacing: 12) {
                    quickIconBadge(symbol: "hand.tap.fill", tint: .indigo)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("3本指フォースタッチ")
                            .font(.system(size: 13))
                        Text(state.config.forceTouch.action.displayName)
                            .settingsCaption()
                    }
                    Spacer()
                    Toggle("", isOn: $state.config.forceTouch.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.vertical, 1)

                HStack(spacing: 12) {
                    quickIconBadge(symbol: "menubar.rectangle", tint: .teal)
                    Text("メニューバー表示")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("", selection: $state.config.menuBarMode) {
                        Text("非表示").tag(MenuBarMode.hidden)
                        Text("アイコン").tag(MenuBarMode.singleIcon)
                        Text("状態表示").tag(MenuBarMode.expanded)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 210)
                }
                .padding(.vertical, 1)
            }

            // Startup & Runtime Status (merged from General)
            Section {
                Toggle("ログイン時に自動で開く", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                .disabled(state.isStaging)

                if let issue = state.launchAtLoginIssue {
                    InlineAlertCard(
                        icon: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: issue.needsApproval ? "ログイン項目の許可が必要です" : "ログイン時起動を変更できません",
                        message: issue.message,
                        buttonTitle: "ログイン項目を開く…"
                    ) {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }

                HStack(spacing: 12) {
                    StatusPill(
                        label: state.tapActive ? (state.isStaging ? "プレビュー中" : "入力稼働中") : "権限待ち",
                        isOK: state.tapActive
                    )
                    StatusPill(
                        label: state.multitouchDevices > 0 ? "トラックパッド接続" : "トラックパッド未検出",
                        isOK: state.multitouchDevices > 0
                    )
                    if !drawer.hiddenIDs.isEmpty {
                        Text("収納 \(drawer.hiddenIDs.count)件")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, SettingsStyle.rowInset)
            } header: {
                Text("起動と稼働状態")
            } footer: {
                Text("常駐中にランチャーや Spotlight から「Facet」を起動すると、この設定ウィンドウが前面に表示されます。")
            }

            // About & Management (merged from General)
            Section("アプリ情報と管理") {
                HStack(spacing: 12) {
                    FacetAppIconView(size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Facet")
                                .font(.system(size: 14, weight: .semibold))
                            if state.isStaging {
                                Text("Staging Preview")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.indigo)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.indigo.opacity(0.14), in: Capsule())
                            }
                        }
                        Text("バージョン \(appVersion) · macOS の入力・ウィンドウ・メニューバーをひとつに。")
                            .settingsCaption()
                    }
                    Spacer()
                }
                .padding(.vertical, SettingsStyle.rowInset)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("初期設定に戻す")
                            .font(.system(size: 13))
                        Text("キー割当やスクロール設定を既定値にリセットします")
                            .settingsCaption()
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
                            .settingsCaption()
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

    private func quickIconBadge(symbol: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: 26, height: 26)
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    private var antiSleepExplanation: String {
        let protection = state.helperAvailable
            ? "オンの間は、無操作時や画面を閉じたときのスリープを防止します。"
            : "オンの間は、無操作時のスリープを防止します。"
        switch state.config.menuBarMode {
        case .singleIcon: return protection + "メニューバーのアイコンが緑色になります。"
        case .expanded: return protection + "メニューバーの CPU・GPU・RAM 表示の背景が薄い緑色になります。"
        case .hidden: return protection
        }
    }

    private var antiSleepSubtitle: String {
        if let detail = state.antiSleepState.protection?.detail, state.antiSleepState.isActive {
            return detail
        }
        return "Mac の自動スリープを一時的に無効にします"
    }
}

private struct StatusPill: View {
    let label: String
    let isOK: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isOK ? Color.green : Color.orange)
                .frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}
