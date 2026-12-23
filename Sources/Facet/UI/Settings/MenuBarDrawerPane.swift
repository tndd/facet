import SwiftUI
import AppKit
import FacetCore

struct MenuBarDrawerPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var drawer: DrawerStore

    var body: some View {
        let stored = drawer.icons.filter { drawer.hiddenIDs.contains($0.id) }
        let visible = drawer.icons.filter { !drawer.hiddenIDs.contains($0.id) && $0.protectedReason == nil }
        let thirdPartyVisible = visible.filter { !$0.isMacStandard }
        let macStandardVisible = visible.filter { $0.isMacStandard }

        Form {
            Section {
                HStack(spacing: 12) {
                    ForEach(MenuBarMode.allCases, id: \.self) { mode in
                        MenuBarModePreviewCard(
                            mode: mode,
                            isSelected: state.config.menuBarMode == mode,
                            antiSleepActive: state.antiSleepState.isActive
                        ) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                state.config.menuBarMode = mode
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("表示スタイル")
            } footer: {
                Text("「非表示」を選んでもランチャーや Alfred から Facet を開くことでいつでも設定画面を表示できます。表示位置はメニューバー上で ⌘ ドラッグした場所が記憶されます。")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("収納中のアイコン：\(stored.count) 件")
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                        if let msg = drawer.statusMessage {
                            Text(msg)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else if state.isStaging {
                            Text("ステージングプレビューでは一覧表示のみ確認できます（本番の収納状態は保護されます）")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("ノッチ領域を活用して不要なメニューバーアイコンを隠します")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if drawer.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button {
                        state.refreshDrawerList()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("一覧を再読み込み")
                    Button("すべて戻す") {
                        state.restoreAllDrawerIcons()
                    }
                    .controlSize(.small)
                    .disabled(drawer.hiddenIDs.isEmpty || drawer.isBusy || state.isStaging)
                }
                .padding(.vertical, 2)
            } header: {
                Text("アイコンの収納")
            }

            if drawer.icons.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "menubar.arrow.up.rectangle")
                            .foregroundStyle(.secondary)
                        Text("取得できるメニューバーアイコンがありません。アクセシビリティ権限を確認してください。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                if !stored.isEmpty {
                    Section("収納中（\(stored.count)）") {
                        ForEach(stored) { icon in
                            DrawerIconRow(
                                icon: icon,
                                isHidden: true,
                                disabled: drawer.isBusy || state.isStaging
                            ) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                    }
                }

                Section("他社製アプリ（\(thirdPartyVisible.count)）") {
                    if thirdPartyVisible.isEmpty {
                        Text("収納できる他社製アプリのアイコンはありません")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(thirdPartyVisible) { icon in
                            DrawerIconRow(
                                icon: icon,
                                isHidden: false,
                                disabled: drawer.isBusy || state.isStaging
                            ) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                    }
                }

                Section("macOS 標準（\(macStandardVisible.count)）") {
                    if macStandardVisible.isEmpty {
                        Text("収納できる macOS 標準アイコンはありません")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(macStandardVisible) { icon in
                            DrawerIconRow(
                                icon: icon,
                                isHidden: false,
                                disabled: drawer.isBusy || state.isStaging
                            ) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DrawerIconRow: View {
    let icon: MenuIcon
    let isHidden: Bool
    let disabled: Bool
    let onToggle: () -> Void

    private var appIconImage: NSImage? {
        guard let path = NSRunningApplication(processIdentifier: icon.pid)?.bundleURL?.path else { return nil }
        return DashboardIconCache.shared.icon(forAppPath: path)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let img = appIconImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }

            Text(icon.title)
                .font(.system(size: 13))

            if icon.isMacStandard && isHidden {
                Text("macOS 標準")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Spacer()

            Button(isHidden ? "戻す" : "収納") {
                onToggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isHidden ? Color.accentColor : nil)
            .disabled(disabled)
        }
        .padding(.vertical, 1)
    }
}
