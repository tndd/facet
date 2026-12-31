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

/// 細いバーと丸いつまみの音量スライダー。100% を超えた分は色を変える。
struct VolumeSlider: View {
    let value: Double
    var maxValue: Double = 1
    let label: String
    let onChange: (Double) -> Void

    private static let knob: CGFloat = 20
    private static let track: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - Self.knob)
            let offset = travel * CGFloat(max(0, min(1, value / maxValue)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14)).frame(height: Self.track)
                Capsule().fill(value > 1 ? Color.orange : Color.accentColor)
                    .frame(width: offset + Self.knob / 2 + Self.track / 2, height: Self.track)
                Circle().fill(Color.white)
                    .frame(width: Self.knob, height: Self.knob)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .offset(x: offset)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let ratio = Double((drag.location.x - Self.knob / 2) / travel)
                onChange(max(0, min(1, ratio)) * maxValue)
            })
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            onChange(max(0, min(maxValue, value + step)))
        }
    }
}

/// 曲線の形で選ぶプリセットのタイル。
struct EQPresetTiles: View {
    let presets: [EQPreset]
    let selectedID: String?
    let onSelect: (EQPreset) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
            ForEach(presets) { preset in
                let selected = preset.id == selectedID
                Button { onSelect(preset) } label: {
                    VStack(spacing: 3) {
                        EQCurve(gains: preset.gains)
                            .stroke(selected ? Color.accentColor : Color.secondary, lineWidth: 1.4)
                            .frame(height: 18)
                        Text(preset.name)
                            .font(.system(size: 9.5))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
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

/// ポップオーバーのサウンド欄。音量のすぐ下にイコライザを置く。
struct SoundPopoverCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: SoundStore
    let onHeightChange: (CGFloat) -> Void
    /// 全体の音量より下（アプリとイコライザ）を開いているか。
    @AppStorage("facet.sound.detailsExpanded") private var expanded = false

    private static let rowHeight: CGFloat = 24
    private static let visibleRows = 4

    private var sound: SoundConfig { state.config.sound }

    private var processing: Bool {
        guard #available(macOS 14.2, *) else { return false }
        return sound.enabled && store.permission == .authorized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            masterRow
            if processing {
                detailsHeader
                if expanded {
                    apps
                    equalizer
                }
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
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: SoundCardHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(SoundCardHeightKey.self, perform: onHeightChange)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var detailsHeader: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                Text("詳細").fontWeight(.semibold)
                Spacer()
                Text(summary).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11))
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "展開中" : "折りたたみ中")
    }

    private var summary: String {
        var parts: [String] = []
        if !store.apps.isEmpty { parts.append("\(store.apps.count)アプリ") }
        parts.append(sound.eqEnabled ? (sound.matchingPreset?.name ?? "カスタム") : "EQオフ")
        return parts.joined(separator: "・")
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
                VolumeSlider(value: volume, label: "全体の音量") { state.sound.setMasterVolume($0) }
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
            VolumeSlider(value: volume, maxValue: AppSoundSetting.maxVolume, label: "\(app.name)の音量") { value in
                state.updateAppSound(app.id, name: app.name) {
                    // 100% の近くは吸い付かせ、加工なしに戻しやすくする。
                    $0.volume = abs(value - 1) < 0.04 ? 1 : value
                    $0.muted = false
                }
            }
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
        VStack(spacing: 5) {
            HStack {
                Text("イコライザ")
                Spacer()
                if sound.eqEnabled && sound.matchingPreset == nil {
                    Text("カスタム").foregroundStyle(.secondary)
                }
                Toggle("イコライザ", isOn: $state.config.sound.eqEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            .font(.system(size: 11))
            if sound.eqEnabled {
                EQPresetTiles(presets: sound.presets, selectedID: sound.matchingPreset?.id) {
                    state.selectPreset($0)
                }
            }
        }
    }
}
