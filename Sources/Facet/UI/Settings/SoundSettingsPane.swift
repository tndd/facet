import FacetCore
import SwiftUI

struct SoundSettingsPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: SoundStore
    @State private var confirmingRemoval = false
    /// この画面で触ったアプリ。初期状態を通過しても、操作中の行を消さない。
    @State private var touched: [String: String] = [:]

    private var sound: SoundConfig { state.config.sound }
    private var supported: Bool { store.permission != .unavailable }

    var body: some View {
        Form {
            if supported {
                featureSection
                appSection
                equalizerSection
            } else {
                Section {
                    Text("アプリ別の音量とイコライザには macOS 14.2 以降が必要です。")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { state.sound.refresh() }
    }

    private var featureSection: some View {
        Section {
            Toggle("アプリ別の音量とイコライザ", isOn: Binding(
                get: { sound.enabled }, set: { state.setSoundEnabled($0) }
            ))
            LabeledContent("システムオーディオ録音") {
                switch store.permission {
                case .authorized: Text("許可済み").foregroundStyle(.green)
                case .denied: Button("システム設定を開く") { state.sound.requestAccess() }
                default: Button("許可する") { state.sound.requestAccess() }
                }
            }
            if let message = store.errorMessage {
                Text(message).foregroundStyle(.red)
            }
            if state.isStaging {
                Text("ステージング版では音を加工しません。").foregroundStyle(.secondary)
            }
        } footer: {
            Text("音を加工するために録音の許可を使います。音声は保存も送信もしません。加工している間は、メニューバーに録音中の表示が出ます。")
        }
    }

    /// オフの間は1行に畳み、選んでいるプリセットを灰色の LED で示す。
    private var equalizing: Bool { sound.enabled && sound.eqEnabled }

    private var equalizerSection: some View {
        Section {
            Toggle(isOn: $state.config.sound.eqEnabled) {
                HStack(spacing: 8) {
                    Text("全体のイコライザ")
                    Spacer()
                    if !equalizing, let preset = sound.selectedPreset {
                        Text(preset.name).foregroundStyle(.secondary).lineLimit(1)
                        EQMeter(gains: sound.gains, active: false)
                    }
                }
            }
            if equalizing {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 6) {
                        EQPresetTiles(presets: sound.presets, selectedID: sound.selectedPresetID,
                                      columns: 5, activeGains: sound.gains, onSelect: state.selectPreset)
                            .frame(maxWidth: .infinity)
                        Button(action: state.createPreset) {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 36, height: 45)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .accessibilityLabel("新規追加")
                        .help("プリセットを新規追加")
                    }
                    EqualizerBandsView(gains: sound.gains) { index, gain in
                        state.config.sound.gains[index] = gain
                        state.config.sound.eqEnabled = true
                    }
                    presetEditor
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("イコライザ")
        }
        .disabled(!sound.enabled)
    }

    /// 選んでいるプリセットの名前と保存を1行に置く。名前とゲインはまとめて確定する。
    private var presetEditor: some View {
        let preset = sound.selectedPreset
        return HStack(spacing: 6) {
            Image(systemName: "pencil").foregroundStyle(.secondary)
            TextField("プリセット名", text: Binding(
                get: { sound.draftName ?? preset?.name ?? "" },
                set: { state.config.sound.draftName = $0 }
            ))
            .textFieldStyle(.plain)
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .font(.system(size: 12, weight: .semibold))
            .frame(minWidth: 72, maxWidth: 146)
            .id(preset?.id)
            if sound.hasUnsavedChanges {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text("未保存").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 0)
            if sound.hasUnsavedChanges {
                Button { state.config.sound.revertPreset() } label: {
                    Label("元に戻す", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(PresetButtonStyle(.plain))
            } else if let preset {
                if sound.isModifiedBuiltIn(id: preset.id) {
                    Button("初期状態に戻す") { confirmingRemoval = true }
                        .buttonStyle(PresetButtonStyle(.plain))
                } else if Equalizer.builtInPreset(id: preset.id) == nil {
                    Button("削除", role: .destructive) { confirmingRemoval = true }
                        .buttonStyle(PresetButtonStyle(.plain))
                }
            }
            Button("別名で保存") { state.config.sound.savePresetAsCopy() }
                .buttonStyle(PresetButtonStyle(.secondary))
                .disabled(preset != nil && sound.editedName.isEmpty)
            if preset != nil {
                Button("保存") { state.config.sound.saveSelectedPreset() }
                    .buttonStyle(PresetButtonStyle(.primary))
                    .disabled(!sound.hasUnsavedChanges || sound.editedName.isEmpty)
                    .keyboardShortcut("s")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
        .confirmationDialog(removalTitle, isPresented: $confirmingRemoval) {
            if let preset {
                Button(sound.isModifiedBuiltIn(id: preset.id) ? "初期状態に戻す" : "削除", role: .destructive) {
                    state.config.sound.removePreset(id: preset.id)
                }
            }
        }
    }

    private var removalTitle: String {
        guard let preset = sound.selectedPreset else { return "" }
        return sound.isModifiedBuiltIn(id: preset.id)
            ? "「\(preset.name)」の名前と値を初期状態に戻しますか？"
            : "「\(preset.name)」を削除しますか？"
    }

    /// 起動中のアプリに、起動していないが設定が残るアプリを足す。
    private var rows: [(id: String, name: String, path: String?, playing: Bool)] {
        var result = store.apps.map { (id: $0.id, name: $0.name, path: Optional($0.bundlePath), playing: $0.isPlaying) }
        let shown = Set(result.map(\.id))
        let names = touched.merging(sound.apps.map { ($0.id, $0.name) }) { _, saved in saved }
        result += names.filter { !shown.contains($0.key) }
            .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
            .map { (id: $0.key, name: $0.value, path: nil, playing: false) }
        return result
    }

    private var appSection: some View {
        Section {
            if rows.isEmpty {
                Text("音を出しているアプリがここに表示されます。").foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.id) { row in
                appRow(id: row.id, name: row.name, path: row.path, playing: row.playing)
            }
            Button("すべて元の音に戻す") { state.resetSound() }
                .disabled(sound.apps.isEmpty && !sound.eqEnabled)
        } header: {
            Text("アプリごとの設定")
        } footer: {
            Text("ブラウザはタブごとではなく、アプリ全体の調整になります。")
        }
        .disabled(!sound.enabled)
    }

    private func appRow(id: String, name: String, path: String?, playing: Bool) -> some View {
        let setting = sound.setting(for: id) ?? AppSoundSetting(id: id, name: name)
        func update(_ change: (inout AppSoundSetting) -> Void) {
            if touched[id] == nil { touched[id] = name }
            state.updateAppSound(id, name: name, change)
        }
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                SoundAppIcon(bundlePath: path)
                Text(name).lineLimit(1)
                if !playing { Text("停止中").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Toggle("消音", isOn: Binding(get: { setting.muted }, set: { value in update { $0.muted = value } }))
                    .toggleStyle(.checkbox)
                VolumeSlider(value: setting.volume, maxValue: AppSoundSetting.maxVolume, label: "\(name)の音量") { value in
                    update { $0.volume = abs(value - 1) < 0.04 ? 1 : value }
                }
                .frame(width: 140)
                Text("\(Int((setting.volume * 100).rounded()))%")
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            }
            HStack {
                Picker("EQ", selection: Binding(get: { setting.presetID ?? "" }, set: { value in
                    update { $0.presetID = value.isEmpty ? nil : value }
                })) {
                    Text("全体と同じ").tag("")
                    ForEach(sound.presets) { Text($0.name).tag($0.id) }
                }
                Picker("出力先", selection: Binding(get: { setting.outputDeviceUID ?? "" }, set: { value in
                    update { $0.outputDeviceUID = value.isEmpty ? nil : value }
                })) {
                    Text("変更しない").tag("")
                    ForEach(store.outputs) { Text($0.name).tag($0.uid) }
                    if let uid = setting.outputDeviceUID, !store.outputs.contains(where: { $0.uid == uid }) {
                        Text("未接続の装置").tag(uid)
                    }
                }
            }
            .controlSize(.small)
        }
    }
}

private struct PresetButtonStyle: ButtonStyle {
    enum Kind { case plain, secondary, primary }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled

    init(_ kind: Kind) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        let primary = kind == .primary
        let fill = primary ? Color(red: 0.47, green: 0.84, blue: 1)
            : Color.primary.opacity(kind == .secondary ? 0.08 : 0)
        return configuration.label
            .font(.system(size: 11.5, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Color(red: 0.06, green: 0.14, blue: 0.2) : Color.primary)
            .fixedSize()
            .padding(.horizontal, primary ? 17 : 9)
            .frame(height: 30)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.42)
    }
}
