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
                EQPresetTiles(presets: sound.presets, selectedID: sound.selectedPresetID, onAdd: {
                    state.config.sound.addPreset(name: "新しいプリセット", gains: Equalizer.flat)
                }) {
                    state.selectPreset($0)
                }
                HStack(spacing: 0) {
                    ForEach(0..<Equalizer.bandCount, id: \.self) { band($0) }
                }
                presetEditor
            }
        } header: {
            Text("イコライザ")
        }
        .disabled(!sound.enabled)
    }

    /// 選んでいるプリセットの名前と保存。名前は入力した時点で反映する。
    @ViewBuilder private var presetEditor: some View {
        let preset = sound.selectedPreset
        if let preset {
            PresetNameField(name: preset.name) { state.config.sound.renamePreset(id: preset.id, name: $0) }
                .id(preset.id)
        }
        HStack {
            if sound.hasUnsavedGains {
                Text("未保存の変更があります").foregroundStyle(.secondary)
            }
            Spacer()
            if let preset, !sound.hasUnsavedGains {
                if sound.isModifiedBuiltIn(id: preset.id) {
                    Button("初期状態に戻す") { confirmingRemoval = true }
                } else if Equalizer.builtInPreset(id: preset.id) == nil {
                    Button("削除", role: .destructive) { confirmingRemoval = true }
                }
            }
            if sound.hasUnsavedGains {
                if preset != nil {
                    Button("元に戻す") { state.config.sound.gains = preset?.gains ?? Equalizer.flat }
                }
                Button("別名で保存") {
                    let name = preset.map { "\($0.name) のコピー" } ?? "新しいプリセット"
                    state.config.sound.addPreset(name: name, gains: sound.gains)
                }
                if preset != nil {
                    Button("保存") { state.config.sound.saveSelectedPreset() }
                        .keyboardShortcut("s")
                }
            }
        }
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

    private func band(_ index: Int) -> some View {
        let gain = sound.gains[index]
        let frequency = Equalizer.frequencies[index]
        let label = frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
        return VStack(spacing: 4) {
            Text(gain > 0 ? "+\(Int(gain))" : "\(Int(gain))")
                .foregroundStyle(.secondary)
            EQBandSlider(value: gain) { value in
                state.config.sound.gains[index] = value
                state.config.sound.eqEnabled = true
            }
            .accessibilityLabel("\(label)Hz")
            Text(label)
        }
        .font(.system(size: 10).monospacedDigit())
        .frame(maxWidth: .infinity)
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

/// 入力中の文字を手元に持ち、日本語の変換中に値を書き戻さないようにする。
private struct PresetNameField: View {
    let name: String
    let onRename: (String) -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(name: String, onRename: @escaping (String) -> Void) {
        self.name = name
        self.onRename = onRename
        _draft = State(initialValue: name)
    }

    var body: some View {
        LabeledContent("名前") {
            TextField("名前", text: $draft)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: 220)
                .focused($focused)
        }
            .onChange(of: draft) { onRename(draft) }
            // 空欄や前後の空白は、入力を終えたときに保存されている名前へそろえる。
            .onChange(of: focused) { if !focused { draft = name } }
            .onSubmit { draft = name }
            .onChange(of: name) {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) != name && !focused { draft = name }
            }
    }
}

/// 中央が 0 dB の縦スライダー。
private struct EQBandSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    private let height: CGFloat = 90

    var body: some View {
        ZStack {
            Capsule().fill(Color.secondary.opacity(0.2)).frame(width: 4)
            Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 12, height: 0.5)
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.accentColor)
                .frame(width: 16, height: 8)
                .offset(y: -CGFloat(value / Equalizer.maxGain) * height / 2)
        }
        .frame(width: 24, height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let ratio = 1 - 2 * Double(drag.location.y / height)
            onChange(max(-Equalizer.maxGain, min(Equalizer.maxGain, (ratio * Equalizer.maxGain).rounded())))
        })
        .accessibilityElement()
        .accessibilityValue("\(Int(value)) デシベル")
        .accessibilityAdjustableAction { direction in
            let step: Double = direction == .increment ? 1 : -1
            onChange(max(-Equalizer.maxGain, min(Equalizer.maxGain, value + step)))
        }
    }
}
