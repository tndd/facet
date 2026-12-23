import SwiftUI
import AppKit
import FacetCore

struct MainSettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                // Subtle macOS System Settings-style app header
                HStack(spacing: 10) {
                    FacetAppIconView(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("Facet")
                                .font(.system(size: 13.5, weight: .semibold))
                            if state.isStaging {
                                Text("STAGING")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.indigo, in: Capsule())
                            }
                        }
                        Text(state.antiSleepState.isActive ? "スリープ防止中" : "常駐ユーティリティ")
                            .font(.system(size: 10.5))
                            .foregroundStyle(state.antiSleepState.isActive ? .green : .secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)

                List(SettingsTab.allCases, selection: $state.selectedTab) { tab in
                    HStack(spacing: 9) {
                        SidebarIconBadge(
                            symbol: tab.symbol,
                            topColor: tab.badgeColors.top,
                            bottomColor: tab.badgeColors.bottom
                        )
                        Text(tab.title)
                            .font(.system(size: 13))
                    }
                    .padding(.vertical, 2)
                    .tag(tab)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 210, max: 235)
        } detail: {
            Group {
                switch state.selectedTab {
                case .dashboard:   OverviewSettingsPane(state: state, drawer: state.drawer)
                case .launcher:    LauncherSettingsPane(state: state)
                case .notes:       NotesSettingsPane(store: state.noteStore, onOpenBoard: { state.openNotesBoard() })
                case .performance: PerformanceMonitorPane(state: state, telemetry: state.telemetry, analytics: state.analytics)
                case .battery:     BatteryAnalyticsPane(state: state, telemetry: state.telemetry, analytics: state.analytics)
                case .keys:        KeysTriggersPane(state: state, trackpad: state.trackpad)
                case .mouse:       WindowMousePane(state: state)
                case .menuBar:     MenuBarDrawerPane(state: state, drawer: state.drawer)
                case .general:     GeneralPane(state: state)
                }
            }
            .navigationTitle(state.selectedTab.title)
            .frame(minWidth: 490, minHeight: 460)
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 500, idealHeight: 580)
    }
}

// MARK: - 1. Overview (Anti-Sleep & Background Status)

private struct OverviewSettingsPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var drawer: DrawerStore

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
                        Image(systemName: state.antiSleepState.isActive ? "bolt.shield.fill" : "moon.zzz.fill")
                            .font(.system(size: 14, weight: .semibold))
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
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { state.antiSleepState.enabled },
                        set: { state.setAntiSleepEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.vertical, 2)

                Toggle("起動時に自動でオンにする", isOn: $state.config.antiSleepOnLaunch)
            } header: {
                Text("スリープ防止")
            } footer: {
                Text(
                    state.helperAvailable
                        ? "オンの間はメニューバーのアイコンが緑色に変化し、画面を閉じた状態でもスリープを防止します。"
                        : "オンの間はメニューバーのアイコンが緑色に変化し、無操作時のスリープを防止します。"
                )
            }

            // Quick Controls (Daily Toggles)
            Section("クイック操作") {
                HStack(spacing: 12) {
                    quickIconBadge(symbol: "arrow.up.arrow.down", tint: .blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("外付けマウスの縦スクロールを反転")
                            .font(.system(size: 13))
                        Text("トラックパッドのナチュラルな方向は維持します")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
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
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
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

            // Compact Status Strip + Quit Button in 1 clean row
            Section {
                HStack(spacing: 12) {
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
                    }

                    Spacer()

                    Button(state.isStaging ? "プレビューを終了" : "Facet を終了", role: .destructive) {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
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

    private var antiSleepSubtitle: String {
        if let detail = state.antiSleepState.protection?.detail, state.antiSleepState.isActive {
            return detail
        }
        return "Mac の自動スリープを一時的に無効にします"
    }
}

// MARK: - 2. Performance & Battery Telemetry Pane

private struct PerformanceMonitorPane: View {
    let state: AppState
    @ObservedObject var telemetry: LiveTelemetryStore
    @ObservedObject var analytics: PowerAnalyticsStore

    var body: some View {
        Form {
            // Section 1: Twin Performance Cards (4 Uniform Horizontal Bar + Single-Row Glow Dots)
            Section {
                PerformanceTwinCardsView(
                    snapshot: telemetry.snapshot,
                    eHistory: telemetry.eCoreHistory,
                    pHistory: telemetry.pCoreHistory,
                    gpuHistory: telemetry.gpuHistory,
                    powerHistory: telemetry.powerHistory
                )
                .padding(.vertical, 2)
            } header: {
                HStack(spacing: 8) {
                    Text("パフォーマンス")
                    Spacer()
                    Text(performanceHeadline)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        state.refreshHeavyDashboardData(forcePowerlog: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("バッテリー履歴とアプリ別エネルギーを再集計")
                }
            }

            // Section 2: Memory (Layout A: Semicircle Pressure Arc + Quiet Top Memory Processes)
            Section {
                MemoryPressureCardView(
                    snapshot: telemetry.snapshot,
                    topProcesses: telemetry.topMemoryProcesses
                )
            } header: {
                HStack {
                    Text("メモリ")
                    Spacer()
                    if telemetry.snapshot.memoryTotal > 0 {
                        Text(formatMemGB(telemetry.snapshot.memoryUsed, telemetry.snapshot.memoryTotal))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Section 3: Compact Battery Charts (Green 24h Battery + Blue 24h Screen-On)
            Section {
                BatteryCompactSummaryCardView(
                    battery: telemetry.snapshot.battery,
                    samples: state.batteryHistory.samples,
                    screenOnHours: telemetry.screenOnHours,
                    slopeStats: analytics.batterySlopeStats,
                    now: telemetry.snapshot.date,
                    onOpenBatteryDetails: { state.selectedTab = .battery }
                )
            } header: {
                Text("バッテリー")
            }

            // Section 4: Standalone Compact Per-App Power Efficiency (always visible!)
            Section {
                AppPowerRateSectionView(
                    powerRates: analytics.appPowerRates,
                    batteryCapacityWh: telemetry.snapshot.battery?.nominalCapacityWh,
                    windowHours: $analytics.energyWindowHours,
                    compact: true,
                    onOpenDetails: { state.selectedTab = .battery }
                )
            } header: {
                Text("アプリの電力効率（時間あたりの消費）")
            }
        }
        .formStyle(.grouped)
    }

    private var performanceHeadline: String {
        if let p = telemetry.snapshot.cpuPerformance, p > 0.30, telemetry.snapshot.eCoreCount > 0 {
            return "高性能コアがブースト中"
        }
        if telemetry.snapshot.eCoreCount > 0 {
            return "省電力コア中心で静かに稼働中"
        }
        return telemetry.snapshot.chipName
    }

    private func formatMemGB(_ used: UInt64, _ total: UInt64) -> String {
        total > 0 ? String(format: "%.1f / %.0f GB", Double(used) / 1_073_741_824, Double(total) / 1_073_741_824) : ""
    }
}

// MARK: - 2b. Dedicated Battery & Power Efficiency Pane

private struct BatteryAnalyticsPane: View {
    let state: AppState
    @ObservedObject var telemetry: LiveTelemetryStore
    @ObservedObject var analytics: PowerAnalyticsStore

    var body: some View {
        Form {
            // Section 1: Detailed Battery KPIs, 24h Charts, Drain Slope & Sleep Status
            Section {
                BatterySectionView(
                    battery: telemetry.snapshot.battery,
                    samples: state.batteryHistory.samples,
                    screenOnHours: telemetry.screenOnHours,
                    summary: analytics.batterySummary,
                    slopeStats: analytics.batterySlopeStats,
                    idleReport: analytics.batteryIdleReport,
                    preventers: analytics.sleepPreventers,
                    sleepDiagnosis: analytics.sleepDiagnosis,
                    sleepDiagnosisRunning: analytics.sleepDiagnosisRunning,
                    onRunSleepDiagnosis: { state.runSleepDiagnosis() },
                    now: telemetry.snapshot.date
                )
            } header: {
                HStack(spacing: 8) {
                    Text("バッテリーと24時間履歴")
                    Spacer()
                    Button {
                        state.refreshHeavyDashboardData(forcePowerlog: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("バッテリー履歴とアプリ別エネルギーを再集計")
                }
            }

            // Section 2: Full Per-App Power Efficiency Ranking (W & %/hr)
            Section {
                AppPowerRateSectionView(
                    powerRates: analytics.appPowerRates,
                    batteryCapacityWh: telemetry.snapshot.battery?.nominalCapacityWh,
                    windowHours: $analytics.energyWindowHours,
                    compact: false
                )
            } header: {
                Text("アプリの電力効率（時間あたりの消費）")
            }

            // Section 3: Total Energy & Sleep Culprits
            Section {
                AppEnergySectionView(
                    items: analytics.appEnergyItems,
                    idleReport: analytics.idleDrainReport,
                    windowHours: $analytics.energyWindowHours
                )
            } header: {
                Text("アプリ別の消費とスリープ中稼働")
            }
        }
        .formStyle(.grouped)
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

// MARK: - 2. Keys & Gestures Pane (with Sheet Rule Editor)

private struct KeysTriggersPane: View {
    @ObservedObject var state: AppState
    let trackpad: TrackpadTelemetryStore
    @State private var editingRuleID: UUID?
    @State private var showEikanaAdvanced = false
    @State private var showForceTouchAdvanced = false

    var body: some View {
        Form {
            // Section 1: Function Key Bindings
            Section {
                Toggle("Fn キーなしで F1〜F12 を直接使う", isOn: $state.config.remapTopRowWithoutFn)

                ForEach($state.config.keyBindings) { $rule in
                    HStack(spacing: 12) {
                        KeycapView(label: rule.keyLabel, isEmphasized: rule.enabled, minWidth: 44)

                        ActionIconBadge(action: rule.action, size: 22)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(cleanActionTitle(rule.action))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(rule.enabled ? .primary : .secondary)
                            if let sub = actionSubtitle(rule.action) {
                                Text(sub)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        Button {
                            editingRuleID = rule.id
                        } label: {
                            Text("編集")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Toggle("", isOn: $rule.enabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        editingRuleID = rule.id
                    }
                }

                Button {
                    let created = state.addNewKeyRule()
                    editingRuleID = created.id
                } label: {
                    Label("割当を追加…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
            } header: {
                Text("キー割当")
            } footer: {
                Text("最上段のファンクションキー単押しでアプリ起動やシステム操作を実行できます。項目をダブルクリックまたは「編集」から変更できます。")
            }

            // Section 2: ⌘英かな
            Section {
                Toggle("左右の Command キー単押しで英数・かなを切り替え", isOn: $state.config.eikana.enabled)

                EikanaKeycapVisual(
                    swapLeftRight: state.config.eikana.swapLeftRight,
                    enabled: state.config.eikana.enabled
                )

                DisclosureGroup("詳細設定", isExpanded: $showEikanaAdvanced) {
                    Toggle("左右の割り当てを入れ替え", isOn: $state.config.eikana.swapLeftRight)
                        .disabled(!state.config.eikana.enabled)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("単押し判定の上限時間")
                            Spacer()
                            Text("\(state.config.eikana.maxTapDurationMs) ms")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(
                            value: Binding(
                                get: { Double(state.config.eikana.maxTapDurationMs) },
                                set: { state.config.eikana.maxTapDurationMs = Int($0) }
                            ),
                            in: 150...800,
                            step: 50
                        )
                        .disabled(!state.config.eikana.enabled)
                    }
                }
            } header: {
                Text("英数・かな切り替え")
            }

            // Section 3: 3-Finger Force Touch
            Section {
                Toggle("3本指フォースタッチを有効にする", isOn: $state.config.forceTouch.enabled)

                Picker("アクション", selection: $state.config.forceTouch.action) {
                    Text("スクリーンセーバーを開始").tag(CuratedAction.startScreenSaver)
                    Text("画面をロック").tag(CuratedAction.lockScreen)
                    Text("外観モードを切り替え").tag(CuratedAction.toggleAppearance)
                    Text("スリープ防止を切り替え").tag(CuratedAction.toggleAntiSleep)
                }
                .disabled(!state.config.forceTouch.enabled)

                LiveTrackpadPadContainer(
                    trackpad: trackpad,
                    requiredStage: state.config.forceTouch.requiredStage,
                    enabled: state.config.forceTouch.enabled
                )

                DisclosureGroup("感度と詳細", isExpanded: $showForceTouchAdvanced) {
                    Picker("押し込み段階", selection: $state.config.forceTouch.requiredStage) {
                        Text("強めのクリック（2段目・推奨）").tag(2)
                        Text("通常のクリック（1段目）").tag(1)
                    }
                    .disabled(!state.config.forceTouch.enabled)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("追加の押し込みしきい値")
                            Spacer()
                            Text(
                                state.config.forceTouch.pressureThreshold < 0.01
                                    ? "即時"
                                    : String(format: "%.2f", state.config.forceTouch.pressureThreshold)
                            )
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        Slider(value: $state.config.forceTouch.pressureThreshold, in: 0.0...0.80, step: 0.05)
                            .disabled(!state.config.forceTouch.enabled)
                    }
                }
            } header: {
                Text("トラックパッド")
            } footer: {
                Text("3本指でトラックパッドを深く押し込むとアクションが発動します。上のプレビューで認識状態をリアルタイムに確認できます。")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { editingRuleID != nil },
            set: { if !$0 { state.cancelKeyCapture(); editingRuleID = nil } }
        )) {
            if let id = editingRuleID {
                KeyRuleEditorSheet(state: state, ruleID: id) {
                    state.cancelKeyCapture()
                    editingRuleID = nil
                }
            }
        }
    }

    private func cleanActionTitle(_ action: CuratedAction) -> String {
        switch action {
        case .launchApp(let path, _):
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return name.isEmpty ? "アプリケーションを起動" : "\(name) を起動"
        case .toggleAppearance:      return "外観モードを切り替え"
        case .keyboardBacklightDown: return "キーボード輝度を下げる"
        case .keyboardBacklightUp:   return "キーボード輝度を上げる"
        case .startScreenSaver:      return "スクリーンセーバーを開始"
        case .lockScreen:            return "画面をロック"
        case .switchSpaceLeft:       return "左の操作スペースへ移動"
        case .switchSpaceRight:      return "右の操作スペースへ移動"
        case .displayBrightnessDown: return "ディスプレイ輝度を下げる"
        case .displayBrightnessUp:   return "ディスプレイ輝度を上げる"
        case .volumeDown:            return "音量を下げる"
        case .volumeUp:              return "音量を上げる"
        case .volumeMute:            return "消音"
        case .eisu:                  return "英数入力"
        case .kana:                  return "かな入力"
        case .toggleAntiSleep:       return "スリープ防止を切り替え"
        }
    }

    private func actionSubtitle(_ action: CuratedAction) -> String? {
        if case .launchApp(let path, let toggleHide) = action {
            return toggleHide ? "起動中は非表示に切り替え・\(path)" : path
        }
        return nil
    }
}

private struct LiveTrackpadPadContainer: View {
    @ObservedObject var trackpad: TrackpadTelemetryStore
    let requiredStage: Int
    let enabled: Bool

    var body: some View {
        LiveTrackpadPadView(
            fingers: trackpad.liveFingers,
            stage: trackpad.liveStage,
            pressure: trackpad.livePressure,
            requiredStage: requiredStage,
            enabled: enabled
        )
    }
}

// MARK: - Native Sheet: Key Rule Editor

private struct KeyRuleEditorSheet: View {
    @ObservedObject var state: AppState
    let ruleID: UUID
    let onDismiss: () -> Void

    private var ruleIndex: Int? {
        state.config.keyBindings.firstIndex(where: { $0.id == ruleID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sheet Title Bar
            HStack {
                Text("キー割当を編集")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            if let idx = ruleIndex {
                let ruleBinding = $state.config.keyBindings[idx]
                let isCapturing = state.capturingRuleID == ruleID

                Form {
                    Section("トリガーキー") {
                        HStack {
                            Text("割り当てるキー")
                            Spacer()
                            Button {
                                if isCapturing {
                                    state.cancelKeyCapture()
                                } else {
                                    state.startKeyCapture(for: ruleID)
                                }
                            } label: {
                                KeycapView(
                                    label: isCapturing ? "キーを入力…" : ruleBinding.wrappedValue.keyLabel,
                                    isCapturing: isCapturing,
                                    minWidth: 86
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Section("アクション") {
                        Picker("動作", selection: Binding(
                            get: { actionKindIndex(ruleBinding.wrappedValue.action) },
                            set: { newIdx in
                                ruleBinding.wrappedValue.action = CuratedAction.selectableCatalog[newIdx]
                            }
                        )) {
                            ForEach(Array(CuratedAction.selectableCatalog.enumerated()), id: \.offset) { offset, item in
                                Text(catalogLabel(item)).tag(offset)
                            }
                        }

                        if case .launchApp(let path, let toggleHide) = ruleBinding.wrappedValue.action {
                            HStack(spacing: 10) {
                                ActionIconBadge(action: ruleBinding.wrappedValue.action, size: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(path)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("選択…") {
                                    state.pickApplication(for: ruleID)
                                }
                                .controlSize(.small)
                            }

                            Toggle("前面にある時は非表示に切り替え", isOn: Binding(
                                get: { toggleHide },
                                set: { ruleBinding.wrappedValue.action = .launchApp(path: path, toggleHide: $0) }
                            ))
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)

                Divider()

                HStack {
                    Button("削除", role: .destructive) {
                        state.removeKeyRule(ruleID)
                        onDismiss()
                    }
                    Spacer()
                    Button("完了") {
                        onDismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            } else {
                Text("選択されたルールが見つかりません。")
                    .foregroundStyle(.secondary)
                    .padding(24)
                Button("閉じる", action: onDismiss)
                    .padding(.bottom, 16)
            }
        }
        .frame(width: 410)
    }

    private func actionKindIndex(_ action: CuratedAction) -> Int {
        if case .launchApp = action { return 0 }
        return CuratedAction.selectableCatalog.firstIndex(of: action) ?? 1
    }

    private func catalogLabel(_ action: CuratedAction) -> String {
        if case .launchApp = action { return "アプリケーションを起動" }
        return action.displayName
    }
}

// MARK: - 3. Window & Mouse Pane

private struct WindowMousePane: View {
    @ObservedObject var state: AppState
    @State private var showSpaceAdvanced = false

    var body: some View {
        Form {
            // Section 1: Hover Window Move & Resize Visual Cards
            Section {
                HStack(spacing: 12) {
                    WindowGestureVisualCard(
                        mode: .move,
                        enabled: $state.config.windowControl.moveEnabled,
                        modifier: $state.config.windowControl.moveModifier
                    )
                    WindowGestureVisualCard(
                        mode: .resize,
                        enabled: $state.config.windowControl.resizeEnabled,
                        modifier: $state.config.windowControl.resizeModifier
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Text("ウィンドウ操作")
            } footer: {
                Text("修飾キーを押しながらウィンドウ上でポインタを動かすだけで操作できます。キーボードショートカット使用時は自動で一時停止します。")
            }

            // Section 2: External Mouse Vertical Scroll
            Section {
                Toggle("縦スクロールの方向を反転", isOn: $state.config.scroll.reverseMouseVertical)

                Picker("スクロール単位", selection: $state.config.scroll.scrollUnitMode) {
                    Text("行").tag(ScrollUnitMode.byLines)
                    Text("ピクセル").tag(ScrollUnitMode.byPixels)
                    Text("倍率").tag(ScrollUnitMode.multiplier)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    switch state.config.scroll.scrollUnitMode {
                    case .byLines:
                        HStack {
                            Text("スクロール量")
                            Spacer()
                            Text("\(Int(state.config.scroll.scrollLines)) 行")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.scrollLines, in: 1...12, step: 1)

                    case .byPixels:
                        HStack {
                            Text("スクロール量")
                            Spacer()
                            Text("\(Int(state.config.scroll.scrollPixels)) px")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.scrollPixels, in: 10...160, step: 2)

                    case .multiplier:
                        HStack {
                            Text("速度倍率")
                            Spacer()
                            Text(String(format: "%.1fx", state.config.scroll.mouseScrollSpeed))
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(value: $state.config.scroll.mouseScrollSpeed, in: 0.4...4.0, step: 0.1)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: state.config.scroll.scrollUnitMode)
            } header: {
                Text("外付けマウスのスクロール")
            } footer: {
                Text("トラックパッドの「ナチュラルなスクロール」はそのまま維持し、外付けマウスのホイール操作だけを独立して調整します。")
            }

            // Section 3: Horizontal Scroll -> Spaces
            Section {
                Toggle("横スクロールで操作スペースを切り替え", isOn: $state.config.scroll.horizontalSpaceSwitchEnabled)

                Toggle("左右の移動方向を反転", isOn: $state.config.scroll.horizontalSpaceInvert)
                    .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)

                DisclosureGroup("詳細設定", isExpanded: $showSpaceAdvanced) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("連続切り替えの防止間隔")
                            Spacer()
                            Text("\(state.config.scroll.horizontalSpaceCooldownMs) ms")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Slider(
                            value: Binding(
                                get: { Double(state.config.scroll.horizontalSpaceCooldownMs) },
                                set: { state.config.scroll.horizontalSpaceCooldownMs = Int($0) }
                            ),
                            in: 120...600,
                            step: 20
                        )
                        .disabled(!state.config.scroll.horizontalSpaceSwitchEnabled)
                    }
                }
            } header: {
                Text("操作スペースの切り替え")
            } footer: {
                Text("外付けマウスのチルトホイールや横スクロールホイールに対応しています。トラックパッドのスワイプには干渉しません。")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 4. Menu Bar & Icon Drawer Pane

private struct MenuBarDrawerPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var drawer: DrawerStore

    var body: some View {
        let stored = drawer.icons.filter { drawer.hiddenIDs.contains($0.id) }
        let visible = drawer.icons.filter { !drawer.hiddenIDs.contains($0.id) && $0.protectedReason == nil }
        let thirdPartyVisible = visible.filter { !$0.isMacStandard }
        let macStandardVisible = visible.filter { $0.isMacStandard }

        Form {
            // Section 1: Visual 3-Mode Menu Bar Picker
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
                Text("「非表示」を選んでも Alfred から Facet を開くことでいつでも設定画面を表示できます。表示位置はメニューバー上で ⌘ ドラッグした場所が記憶されます。")
            }

            // Section 2: Drawer Control Summary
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
                // Stored Icons Section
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

                // Third-Party Icons Section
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

                // macOS Standard Icons Section (cleanly separated at bottom as requested)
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
        guard let url = NSRunningApplication(processIdentifier: icon.pid)?.bundleURL else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 18, height: 18)
        return img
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

// MARK: - 5. General & About Pane

private struct GeneralPane: View {
    @ObservedObject var state: AppState
    @State private var showResetConfirm = false

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        // The build scripts stamp CFBundleVersion with "<commit count>.<short hash>"
        // so the exact running build can be told apart; the legacy "1" carries nothing.
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           !build.isEmpty, build != "1" {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        Form {
            // Centered Apple About Header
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

// MARK: - Launcher & Clipboard History Pane

private struct LauncherSettingsPane: View {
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
                        Text("クイックランチャー（プロトタイプ）")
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
                    Button("履歴を開く") {
                        state.toggleLauncher(mode: .clipboard)
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("動作確認")
            } footer: {
                Text("どのアプリを使っていても \(state.config.launcher.hotkey.label) でランチャーを起動できます。先頭に Space を入力するとファイル検索、cb でクリップボード履歴へ即切替できます。")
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
                            .font(.system(size: 12, design: .monospaced))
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
                            .font(.system(size: 12, design: .monospaced))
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
}
