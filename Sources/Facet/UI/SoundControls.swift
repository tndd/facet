import AppKit
import FacetCore
import SwiftUI

/// ポップオーバーと設定画面で共有する操作。
extension AppState {
    func setSoundEnabled(_ enabled: Bool) {
        config.sound.enabled = enabled
        if enabled && soundStore.permission != .authorized { sound.requestAccess() }
    }

    func updateAppSound(_ id: String, name: String, _ change: (inout AppSoundSetting) -> Void) {
        config.sound.update(app: id, name: name, change)
    }

    func selectPreset(_ preset: EQPreset) {
        config.sound.gains = preset.gains
        config.sound.eqEnabled = true
    }

    /// すべてのアプリを OS の音量・出力先へ戻し、全体のイコライザを切る。
    func resetSound() {
        config.sound.resetApps()
        config.sound.eqEnabled = false
    }
}

/// EQ の形を示す小さな折れ線。
struct EQCurve: Shape {
    let gains: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, gain) in gains.enumerated() {
            let point = CGPoint(
                x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(1, gains.count - 1)),
                y: rect.midY - rect.height / 2 * CGFloat(gain / Equalizer.maxGain)
            )
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

struct SoundAppIcon: View {
    let bundlePath: String?

    var body: some View {
        if let bundlePath, let icon = DashboardIconCache.shared.icon(forAppPath: bundlePath) {
            Image(nsImage: icon).resizable().frame(width: 15, height: 15)
        } else {
            Image(systemName: "app.dashed").frame(width: 15, height: 15)
        }
    }
}

private struct SoundCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// ポップオーバーのサウンド欄。音量は中ほど、イコライザは一番下に置く。
struct SoundPopoverCard: View {
    enum Part { case volume, equalizer }
    let part: Part
    @ObservedObject var state: AppState
    @ObservedObject var store: SoundStore
    let onHeightChange: (CGFloat) -> Void

    private static let rowHeight: CGFloat = 24
    private static let visibleRows = 4

    private var sound: SoundConfig { state.config.sound }

    private var processing: Bool {
        guard #available(macOS 14.2, *) else { return false }
        return sound.enabled && store.permission == .authorized
    }

    var body: some View {
        Group {
            switch part {
            case .volume: card { volumeContent }
            case .equalizer:
                if processing { card { equalizer } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: SoundCardHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(SoundCardHeightKey.self, perform: onHeightChange)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
    }

    @ViewBuilder private var volumeContent: some View {
        masterRow
        if processing {
            apps
        } else if store.permission != .unavailable {
            Button(store.permission == .denied ? "録音の許可を設定で確認" : "アプリ別の音量とEQを使う") {
                state.setSoundEnabled(true)
            }
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
        if let message = store.errorMessage {
            Text(message).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2)
        }
    }

    private var masterRow: some View {
        HStack(spacing: 7) {
            Button { state.sound.toggleMasterMute() } label: {
                Image(systemName: store.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 15)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.masterMuted ? "全体の消音を解除" : "全体を消音")
            Text("全体").frame(width: 76, alignment: .leading)
            if let volume = store.masterVolume {
                Slider(value: Binding(get: { volume }, set: { state.sound.setMasterVolume($0) }), in: 0...1)
                    .accessibilityLabel("全体の音量")
                percent(store.masterMuted ? nil : volume)
            } else {
                Text("この出力先は調整できません").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 11))
        .controlSize(.mini)
        .frame(height: Self.rowHeight)
    }

    @ViewBuilder private var apps: some View {
        if store.apps.isEmpty {
            Text("再生中のアプリはありません")
                .font(.system(size: 10)).foregroundStyle(.secondary).padding(.vertical, 3)
        } else {
            let rows = VStack(spacing: 0) { ForEach(store.apps) { appRow($0) } }
            if store.apps.count > Self.visibleRows {
                ScrollView { rows }.frame(height: Self.rowHeight * CGFloat(Self.visibleRows))
            } else {
                rows
            }
        }
    }

    private func appRow(_ app: SoundAppRow) -> some View {
        let setting = sound.setting(for: app.id)
        let volume = setting?.volume ?? 1
        let muted = setting?.muted ?? false
        return HStack(spacing: 7) {
            Button { state.updateAppSound(app.id, name: app.name) { $0.muted.toggle() } } label: {
                SoundAppIcon(bundlePath: app.bundlePath).opacity(muted ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .help(muted ? "消音を解除" : "消音")
            .accessibilityLabel("\(app.name)を\(muted ? "消音解除" : "消音")")
            Text(app.name).lineLimit(1).frame(width: 76, alignment: .leading)
            Slider(value: Binding(
                get: { volume },
                set: { value in
                    state.updateAppSound(app.id, name: app.name) {
                        // 100% の近くは吸い付かせ、加工なしに戻しやすくする。
                        $0.volume = abs(value - 1) < 0.04 ? 1 : value
                        $0.muted = false
                    }
                }
            ), in: 0...AppSoundSetting.maxVolume)
            .accessibilityLabel("\(app.name)の音量")
            percent(muted ? nil : volume)
        }
        .font(.system(size: 11))
        .controlSize(.mini)
        .frame(height: Self.rowHeight)
    }

    private func percent(_ value: Double?) -> some View {
        Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "消音")
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 34, alignment: .trailing)
    }

    private var equalizer: some View {
        VStack(spacing: 2) {
            HStack {
                Text("イコライザ")
                Spacer()
                Menu(sound.eqEnabled ? (sound.matchingPreset?.name ?? "カスタム") : "オフ") {
                    Button("オフ") { state.config.sound.eqEnabled = false }
                    Divider()
                    ForEach(sound.presets) { preset in
                        Button(preset.name) { state.selectPreset(preset) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .font(.system(size: 11))
            if sound.eqEnabled {
                EQCurve(gains: sound.gains)
                    .stroke(Color.accentColor, lineWidth: 1.2)
                    .background(Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 0.5))
                    .frame(height: 26)
                    .accessibilityHidden(true)
            }
        }
    }
}
