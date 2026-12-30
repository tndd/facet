import SwiftUI
import FacetCore

struct KeysTriggersPane: View {
    @ObservedObject var state: AppState
    let trackpad: TrackpadTelemetryStore
    @State private var editingRuleID: UUID?
    @State private var showEikanaAdvanced = false
    @State private var showForceTouchAdvanced = false

    var body: some View {
        Form {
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
                                    .settingsCaption()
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
                    .padding(.vertical, SettingsStyle.rowInset)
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

/// Isolates high-frequency Force Touch live updates so only the trackpad preview redraws.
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

private struct KeyRuleEditorSheet: View {
    @ObservedObject var state: AppState
    let ruleID: UUID
    let onDismiss: () -> Void

    private var ruleIndex: Int? {
        state.config.keyBindings.firstIndex(where: { $0.id == ruleID })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("キー割当を編集")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            if let currentRule = state.config.keyBindings.first(where: { $0.id == ruleID }) {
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
                                    label: isCapturing ? "キーを入力…" : currentRule.keyLabel,
                                    isCapturing: isCapturing,
                                    minWidth: 86
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Section("アクション") {
                        Picker("動作", selection: Binding(
                            get: {
                                let act = state.config.keyBindings.first(where: { $0.id == ruleID })?.action ?? currentRule.action
                                return actionKindIndex(act)
                            },
                            set: { newIdx in
                                guard let idx = state.config.keyBindings.firstIndex(where: { $0.id == ruleID }) else { return }
                                state.config.keyBindings[idx].action = CuratedAction.selectableCatalog[newIdx]
                            }
                        )) {
                            ForEach(Array(CuratedAction.selectableCatalog.enumerated()), id: \.offset) { offset, item in
                                Text(catalogLabel(item)).tag(offset)
                            }
                        }

                        if case .launchApp(let path, let toggleHide) = currentRule.action {
                            HStack(spacing: 10) {
                                ActionIconBadge(action: currentRule.action, size: 24)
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
                                get: {
                                    if case .launchApp(_, let th) = state.config.keyBindings.first(where: { $0.id == ruleID })?.action {
                                        return th
                                    }
                                    return toggleHide
                                },
                                set: { newValue in
                                    guard let idx = state.config.keyBindings.firstIndex(where: { $0.id == ruleID }) else { return }
                                    state.config.keyBindings[idx].action = .launchApp(path: path, toggleHide: newValue)
                                }
                            ))
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)

                Divider()

                HStack {
                    Button("削除", role: .destructive) {
                        onDismiss()
                        state.removeKeyRule(ruleID)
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
