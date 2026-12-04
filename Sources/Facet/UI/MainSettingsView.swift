import SwiftUI
import AppKit
import FacetCore

struct MainSettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $state.selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.symbol)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 192, max: 220)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch state.selectedTab {
                    case .dashboard: DashboardSettingsPane(state: state)
                    case .keys:      KeysTriggersPane(state: state)
                    case .mouse:     WindowMousePane(state: state)
                    case .menuBar:   MenuBarDrawerPane(state: state)
                    case .general:   GeneralPane(state: state)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 480, minHeight: 440)
        }
        .frame(minWidth: 680, idealWidth: 740, minHeight: 480, idealHeight: 540)
    }
}

// MARK: - 1. Dashboard & Anti-Sleep Pane
private struct DashboardSettingsPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("ダッシュボード ＆ スリープ防止")
            .font(.title2.bold())

        // Accessibility Permission Banner
        if !state.accessibilityTrusted {
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("アクセシビリティ権限が必要です")
                            .font(.headline)
                        Text("ウィンドウ操作・英かな・キー割当・スクロール制御・アイコン収納を有効にするには許可が必要です。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("許可を開く…") { state.promptAccessibilityPermission() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(4)
            }
        }

        // Conflict Warning Banner (MenuDrawer / BetterTouchTool / LinearMouse running simultaneously)
        if !state.conflictingApps.isEmpty {
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                        .foregroundStyle(.yellow)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("競合する常駐アプリが起動中です：\(state.conflictingApps.joined(separator: " / "))")
                            .font(.headline)
                        Text("同時起動しているとアイコン収納の押し戻しや、フォースタッチ・スクロール制御の横取りが発生します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("競合アプリを終了") { state.terminateConflictingApps() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(4)
            }
        }

        // System Metrics Cards
        HStack(spacing: 12) {
            MetricCard(title: "CPU", value: formatPct(state.snapshot.cpu), tint: .blue)
            MetricCard(title: "GPU", value: formatPct(state.snapshot.gpu), tint: .purple)
            MetricCard(
                title: "メモリ",
                value: formatMemPct(state.snapshot.memoryUsed, state.snapshot.memoryTotal),
                subtitle: formatMemGB(state.snapshot.memoryUsed, state.snapshot.memoryTotal),
                tint: .orange
            )
            MetricCard(
                title: "バッテリー",
                value: state.snapshot.battery.map { String(format: "%.0f%%", $0.level * 100) } ?? "—",
                subtitle: state.snapshot.battery?.charging == true ? "充電中" : (state.snapshot.battery?.pluggedIn == true ? "電源接続" : ""),
                tint: .green
            )
        }

        // Anti-Sleep Control Card
        GroupBox("スリープ防止（AntiSleep 統合）") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(state.antiSleepState.isActive ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 10, height: 10)
                            Text(state.antiSleepState.isActive ? "スリープ防止 ON（保護中）" : "スリープ防止 OFF")
                                .font(.headline)
                        }
                        Text(state.antiSleepState.protection?.detail ?? "ONにするとMac本体のスリープを防止し、メニューバーアイコンが緑色に変化します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(state.antiSleepState.enabled ? "保護を停止" : "スリープ防止をON") {
                        state.toggleAntiSleep()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(state.antiSleepState.isActive ? .green : .accentColor)
                }

                Divider()
                HStack {
                    Toggle("アプリ起動時にスリープ防止を自動でONにする", isOn: $state.config.antiSleepOnLaunch)
                    Spacer()
                    Label(
                        state.helperAvailable ? "ふた閉じ保護ヘルパー利用可" : "無操作スリープ防止のみ（ヘルパー未導入）",
                        systemImage: state.helperAvailable ? "checkmark.shield.fill" : "shield"
                    )
                    .font(.caption)
                    .foregroundStyle(state.helperAvailable ? .green : .secondary)
                }
            }
            .padding(6)
        }

        // Active Engine Status Summary
        GroupBox("常駐エンジン稼働状態") {
            HStack(spacing: 20) {
                StatusBadge(label: "入力フック (CGEventTap)", ok: state.tapActive)
                StatusBadge(label: "マルチタッチ検知 (\(state.multitouchDevices)台)", ok: state.multitouchDevices > 0)
                StatusBadge(label: "収納中アイコン (\(state.drawerHiddenIDs.count)個)", ok: true)
            }
            .padding(6)
        }
    }

    private func formatPct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0 * 100) } ?? "—" }
    private func formatMemPct(_ used: UInt64, _ total: UInt64) -> String {
        total > 0 ? String(format: "%.0f%%", Double(used) / Double(total) * 100) : "—"
    }
    private func formatMemGB(_ used: UInt64, _ total: UInt64) -> String {
        total > 0 ? String(format: "%.1f / %.0f GB", Double(used) / 1_073_741_824, Double(total) / 1_073_741_824) : ""
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    var subtitle: String = ""
    let tint: Color

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.monospacedDigit().bold()).foregroundStyle(tint)
                Text(subtitle.isEmpty ? " " : subtitle).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(2)
        }
    }
}

private struct StatusBadge: View {
    let label: String
    let ok: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(ok ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(label).font(.caption)
        }
    }
}

// MARK: - 2. Keys, Eikana & Force Touch Pane
private struct KeysTriggersPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("キー割当・⌘英かな・フォースタッチ")
            .font(.title2.bold())

        // Key Bindings Table (F4 / F6 / F7 / F9 / Custom)
        GroupBox("キー割当（厳選トリガー × アクション）") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Fnキーを押さず、F4 / F6 / F7 / F9 などの単押しで直接発動させる（hidutil連携）", isOn: $state.config.remapTopRowWithoutFn)
                    .font(.callout)

                Divider()

                ForEach($state.config.keyBindings) { $rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $rule.enabled).labelsHidden()

                        Button {
                            if state.capturingRuleID == rule.id {
                                state.cancelKeyCapture()
                            } else {
                                state.startKeyCapture(for: rule.id)
                            }
                        } label: {
                            Text(state.capturingRuleID == rule.id ? "キーを入力…" : rule.keyLabel)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .frame(minWidth: 74)
                        }
                        .buttonStyle(.bordered)
                        .tint(state.capturingRuleID == rule.id ? .orange : nil)

                        Text("→").foregroundStyle(.secondary)

                        Picker("", selection: Binding(
                            get: { actionKindIndex(rule.action) },
                            set: { idx in
                                rule.action = CuratedAction.selectableCatalog[idx]
                            }
                        )) {
                            ForEach(Array(CuratedAction.selectableCatalog.enumerated()), id: \.offset) { idx, item in
                                Text(actionCatalogLabel(item)).tag(idx)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 230)

                        if case .launchApp(let path, _) = rule.action {
                            Button(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent + " を変更…") {
                                state.pickApplication(for: rule.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Spacer()

                        Button(role: .destructive) {
                            state.removeKeyRule(rule.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Button("+ キー割当を追加") { state.addNewKeyRule() }
                        .buttonStyle(.bordered)
                    Spacer()
                }
                .padding(.top, 4)
            }
            .padding(6)
        }

        // ⌘英かな
        GroupBox("⌘英かな（左右 Command 単押しで英数 / かな切替）") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("左右 Command キーの単押しで英数／かなを切り替える", isOn: $state.config.eikana.enabled)
                Toggle("左右の割り当てを入れ替える（左⌘=かな / 右⌘=英数）", isOn: $state.config.eikana.swapLeftRight)
                    .disabled(!state.config.eikana.enabled)
                HStack {
                    Text("単押し判定の上限時間：\(state.config.eikana.maxTapDurationMs) ms")
                        .font(.callout)
                    Slider(value: Binding(
                        get: { Double(state.config.eikana.maxTapDurationMs) },
                        set: { state.config.eikana.maxTapDurationMs = Int($0) }
                    ), in: 150...800, step: 50)
                    .disabled(!state.config.eikana.enabled)
                }
            }
            .padding(6)
        }

        // 3-Finger Force Touch
        GroupBox("トラックパッド 3本指フォースタッチ") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("3本指フォースタッチを有効にする", isOn: $state.config.forceTouch.enabled)

                HStack {
                    Text("発動アクション")
                    Spacer()
                    Picker("", selection: $state.config.forceTouch.action) {
                        Text("スクリーンセーバー起動").tag(CuratedAction.startScreenSaver)
                        Text("画面をロック").tag(CuratedAction.lockScreen)
                        Text("ライト / ダークモード切替").tag(CuratedAction.toggleAppearance)
                        Text("スリープ防止を切替").tag(CuratedAction.toggleAntiSleep)
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }
                .disabled(!state.config.forceTouch.enabled)

                HStack {
                    Text("必要な押し込み段階")
                    Spacer()
                    Picker("", selection: $state.config.forceTouch.requiredStage) {
                        Text("2段目押し込み（フォースタッチ・推奨）").tag(2)
                        Text("1段目クリック（通常の押し込み）").tag(1)
                    }
                    .labelsHidden()
                    .frame(width: 260)
                }
                .disabled(!state.config.forceTouch.enabled)

                HStack {
                    Text(String(format: "段階内の追加圧力しきい値：%.2f（0.00=2段目クリック即発動）", state.config.forceTouch.pressureThreshold))
                    Slider(value: $state.config.forceTouch.pressureThreshold, in: 0.0...0.80, step: 0.05)
                }
                .disabled(!state.config.forceTouch.enabled)

                HStack {
                    Text("リアルタイム計測：指 \(state.liveFingers) 本 / 段階 \(state.liveStage)（0=接触, 1=クリック, 2=フォースタッチ） / 圧力 \(String(format: "%.2f", state.livePressure))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(6)
        }
    }

    private func actionKindIndex(_ action: CuratedAction) -> Int {
        if case .launchApp = action { return 0 }
        return CuratedAction.selectableCatalog.firstIndex(of: action) ?? 1
    }

    private func actionCatalogLabel(_ action: CuratedAction) -> String {
        if case .launchApp = action { return "任意のアプリを起動" }
        return action.displayName
    }
}

// MARK: - 3. Window Drag/Resize & Mouse Scroll (LinearMouse) Pane
private struct WindowMousePane: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("ウィンドウ操作 ＆ マウススクロール制御")
            .font(.title2.bold())

        GroupBox("修飾キー + ホバー移動でウィンドウ操作（クリック不要）") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("ホバー中にウィンドウを移動", isOn: $state.config.windowControl.moveEnabled)
                    Spacer()
                    Picker("", selection: $state.config.windowControl.moveModifier) {
                        ForEach(ModifierKey.allCases, id: \.self) { m in Text(m.label).tag(m) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .disabled(!state.config.windowControl.moveEnabled)
                }
                HStack {
                    Toggle("ホバー中にウィンドウを拡大縮小（掴んだ端を基準にリサイズ）", isOn: $state.config.windowControl.resizeEnabled)
                    Spacer()
                    Picker("", selection: $state.config.windowControl.resizeModifier) {
                        ForEach(ModifierKey.allCases, id: \.self) { m in Text(m.label).tag(m) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .disabled(!state.config.windowControl.resizeEnabled)
                }
                Text("修飾キーを押しながらウィンドウ上でマウスを動かすだけで操作できます（キーボードショートカット併用時は自動で抑止します）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(6)
        }

        GroupBox("マウス左右スクロール → 仮想デスクトップ（Spaces）切替") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("外付けマウスの左右スクロールで仮想デスクトップを切り替える（トラックパッドは除外）", isOn: $state.config.scroll.horizontalSpaceSwitchEnabled)
                Toggle("左右の移動方向を反転する", isOn: $state.config.scroll.horizontalSpaceInvert)
                    .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)
                HStack {
                    Text("連続切り替え防止クールダウン：\(state.config.scroll.horizontalSpaceCooldownMs) ms")
                    Slider(value: Binding(
                        get: { Double(state.config.scroll.horizontalSpaceCooldownMs) },
                        set: { state.config.scroll.horizontalSpaceCooldownMs = Int($0) }
                    ), in: 120...600, step: 20)
                    .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)
                }
            }
            .padding(6)
        }

        GroupBox("外付けマウス スクロール制御（LinearMouse 統合）") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("外付けマウスの縦スクロール方向を反転する（トラックパッドは自然なスクロールを維持）", isOn: $state.config.scroll.reverseMouseVertical)

                HStack {
                    Text("スクロール単位モード")
                    Spacer()
                    Picker("", selection: $state.config.scroll.scrollUnitMode) {
                        ForEach(ScrollUnitMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 340)
                }

                switch state.config.scroll.scrollUnitMode {
                case .byLines:
                    HStack {
                        Text("スクロール量：\(Int(state.config.scroll.scrollLines)) 行")
                            .frame(width: 140, alignment: .leading)
                        Slider(value: $state.config.scroll.scrollLines, in: 1...12, step: 1)
                    }
                case .byPixels:
                    HStack {
                        Text("スクロール量：\(Int(state.config.scroll.scrollPixels)) px")
                            .frame(width: 140, alignment: .leading)
                        Slider(value: $state.config.scroll.scrollPixels, in: 10...160, step: 2)
                    }
                case .multiplier:
                    HStack {
                        Text(String(format: "速度倍率：%.1fx", state.config.scroll.mouseScrollSpeed))
                            .frame(width: 140, alignment: .leading)
                        Slider(value: $state.config.scroll.mouseScrollSpeed, in: 0.4...4.0, step: 0.1)
                    }
                }
            }
            .padding(6)
        }
    }
}

// MARK: - 4. Menu Bar Mode & MenuDrawer Storage Pane
private struct MenuBarDrawerPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("メニューバー表示 ＆ アイコン収納（MenuDrawer 統合）")
            .font(.title2.bold())

        GroupBox("このアプリのメニューバー表示モード") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("表示モード", selection: $state.config.menuBarMode) {
                    ForEach(MenuBarMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text("「非表示」を選んだ場合でも Alfred で「Facet」を選択するとメニュー画面が表示されます。拡張モードではアプリアイコンを表示せず状態バーのみとなり、スリープ防止ON時は緑色に変化します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(6)
        }

        GroupBox("他アプリのメニューバーアイコン収納（ノッチ回避・画面収録権限不要）") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button("一覧を更新") { state.refreshDrawerList() }
                    Button("すべて取り出す") { state.restoreAllDrawerIcons() }
                        .disabled(state.drawerHiddenIDs.isEmpty || state.drawerBusy)
                    Spacer()
                    if state.drawerBusy {
                        ProgressView().controlSize(.small)
                    }
                }

                if let msg = state.drawerStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                if state.drawerIcons.isEmpty {
                    Text("取得できるメニューバーアイコンがありません（アクセシビリティ権限を確認してください）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let stored = state.drawerIcons.filter { state.drawerHiddenIDs.contains($0.id) }
                    let visible = state.drawerIcons.filter { !state.drawerHiddenIDs.contains($0.id) && $0.protectedReason == nil }
                    let thirdPartyVisible = visible.filter { !$0.isMacStandard }
                    let macStandardVisible = visible.filter { $0.isMacStandard }

                    if !stored.isEmpty {
                        Text("収納中（\(stored.count)）").font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(stored) { icon in
                            DrawerIconRow(icon: icon, isHidden: true, disabled: state.drawerBusy) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                        Divider().padding(.vertical, 4)
                    }

                    Text("サードパーティのアイコン（\(thirdPartyVisible.count)）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    if thirdPartyVisible.isEmpty {
                        Text("収納できるサードパーティのアイコンはありません")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(thirdPartyVisible) { icon in
                            DrawerIconRow(icon: icon, isHidden: false, disabled: state.drawerBusy) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                    }

                    Divider().padding(.vertical, 4)

                    Text("macOS 標準のアイコン（\(macStandardVisible.count)）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    if macStandardVisible.isEmpty {
                        Text("収納できる macOS 標準アイコンはありません")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(macStandardVisible) { icon in
                            DrawerIconRow(icon: icon, isHidden: false, disabled: state.drawerBusy) {
                                state.toggleDrawerIcon(icon)
                            }
                        }
                    }
                }
            }
            .padding(6)
        }
    }
}

private struct DrawerIconRow: View {
    let icon: MenuIcon
    let isHidden: Bool
    let disabled: Bool
    let onToggle: () -> Void

    private var appIconImage: NSImage? {
        guard let url = NSRunningApplication(processIdentifier: icon.pid)?.bundleURL else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 16, height: 16)
        return img
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isHidden ? "checkmark.square.fill" : "square")
                .foregroundStyle(isHidden ? Color.accentColor : Color.secondary)
            if let img = appIconImage {
                Image(nsImage: img)
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Text(icon.title).font(.callout)
            if icon.isMacStandard && isHidden {
                Text("macOS標準")
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(isHidden ? "取り出す" : "収納する") { onToggle() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.vertical, 1)
    }
}

// MARK: - 5. General Pane
private struct GeneralPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("一般設定")
            .font(.title2.bold())

        GroupBox("起動と操作") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Macログイン時に Facet を自動起動する", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                Text("Alfred から「Facet」を起動すると、常駐中であってもこの画面が前面に表示されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(6)
        }

        GroupBox("メンテナンス") {
            HStack {
                Button("キー・マウス設定を初期値に戻す") {
                    state.config = AppConfig()
                }
                Spacer()
                Button("Facet を終了", role: .destructive) {
                    NSApp.terminate(nil)
                }
            }
            .padding(6)
        }
    }
}
