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

/// EQ の形を LED 風の目盛りで示す。低音から高音へ色を変え、`active` でなければ灰色にする。
struct EQMeter: View {
    let gains: [Double]
    let active: Bool
    /// nil なら置かれた場所の横幅いっぱいに広げる。
    var width: CGFloat? = 68

    private static let blocks = 5

    var body: some View {
        Canvas { context, size in
            guard !gains.isEmpty else { return }
            // 帯域の間隔は 2pt で固定し、残りの幅をブロックに充てる。
            let count = CGFloat(gains.count)
            let block = CGSize(width: (size.width - 2 * (count - 1)) / count, height: 2.8)
            let columnStep = (size.width - block.width) / CGFloat(max(1, gains.count - 1))
            let rowStep = (size.height - block.height) / CGFloat(Self.blocks - 1)
            for (band, gain) in gains.enumerated() {
                // 中央の 3 段が 0 dB。下げ切っても 1 段は残す。
                let lit = max(1, min(Self.blocks, Int((3 + gain / 2.5).rounded())))
                for level in 0..<Self.blocks {
                    let rect = CGRect(
                        origin: CGPoint(x: CGFloat(band) * columnStep,
                                        y: size.height - block.height - CGFloat(level) * rowStep),
                        size: block
                    )
                    let color = level >= lit ? Color.primary.opacity(0.16)
                        : active ? Self.color(band) : Color.secondary
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(color))
                }
            }
        }
        .frame(width: width, height: 18)
        .accessibilityHidden(true)
    }

    private static func color(_ band: Int) -> Color {
        Color(hue: Double(265 - band * 11) / 360, saturation: 0.55, brightness: 0.94)
    }
}

/// 細いバーと、バーの高さに収まる縦長のつまみの音量スライダー。100% を超えた分は色を変える。
struct VolumeSlider: View {
    let value: Double
    var maxValue: Double = 1
    var muted = false
    let label: String
    let onChange: (Double) -> Void

    private static let knob: CGFloat = 9
    private static let track: CGFloat = 18
    /// 丸い端からつまみがはみ出さないための余白。
    private static let inset: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - Self.knob - Self.inset * 2)
            let offset = Self.inset + travel * CGFloat(max(0, min(1, value / maxValue)))
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.14))
                    Rectangle().fill(muted ? Color.secondary.opacity(0.5) : value > 1 ? Color.orange : Color.accentColor)
                        .frame(width: offset + Self.knob / 2)
                }
                .clipShape(Capsule())
                Capsule().fill(Color.white)
                    .frame(width: Self.knob)
                    .shadow(color: .black.opacity(0.35), radius: 1)
                    .offset(x: offset)
            }
            .frame(height: Self.track)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let ratio = Double((drag.location.x - Self.inset - Self.knob / 2) / travel)
                onChange(max(0, min(1, ratio)) * maxValue)
            })
        }
        .frame(height: Self.track)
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
    var columns = 4
    let onSelect: (EQPreset) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
            ForEach(presets) { preset in
                let selected = preset.id == selectedID
                Button { onSelect(preset) } label: {
                    VStack(spacing: 3) {
                        // オフは目盛りを出さず、名前をタイルの中央に置く。
                        let off = preset.id == "off"
                        EQMeter(gains: preset.gains, active: selected)
                            .opacity(off ? 0 : 1)
                        Text(preset.name)
                            .font(.system(size: 9.5))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .offset(y: off ? -10.5 : 0)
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

/// 高さを 0 から中身の高さまで連続で変える。途中の高さもポップオーバーへ伝わる。
private struct Reveal: ViewModifier, Animatable {
    var progress: CGFloat
    @State private var fullHeight: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.height, initial: true) { _, height in fullHeight = height }
            })
            .frame(height: fullHeight * progress, alignment: .top)
            .clipped()
            .opacity(Double(progress))
            .allowsHitTesting(progress == 1)
            .accessibilityHidden(progress == 0)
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

/// ポップオーバーのサウンド欄。音量とイコライザは別のカードにする。
struct SoundPopoverCard: View {
    enum Part { case volume, equalizer }
    let part: Part
    @ObservedObject var state: AppState
    @ObservedObject var store: SoundStore
    let onHeightChange: (CGFloat) -> Void
    /// アプリごとの音量を開いているか。
    @AppStorage("facet.sound.detailsExpanded") private var expanded = false
    @State private var choosingPreset = false

    private static let rowHeight: CGFloat = 24
    private static let visibleRows = 4
    private static let appRowHeight = rowHeight + 22
    private static let chevronWidth: CGFloat = 14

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
        if processing {
            // 閉じているときに隙間が残らないよう、間隔は中身の側に持たせる。
            VStack(alignment: .leading, spacing: 0) {
                masterRow
                VStack(alignment: .leading, spacing: 0) { apps }
                    .padding(.top, 4)
                    .modifier(Reveal(progress: expanded ? 1 : 0))
                    // AppStorage の変更は withAnimation が効かないので、値を指定して動かす。
                    .animation(Self.animation, value: expanded)
            }
        } else {
            masterRow
        }
        if !processing, store.permission != .unavailable {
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

    /// アプリごとの音量の開閉。全体音量の行の右端に置く。
    private var expandButton: some View {
        Button { expanded.toggle() } label: {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: Self.chevronWidth, height: Self.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "アプリごとの音量を閉じる" : "アプリごとの音量を開く")
        .accessibilityLabel(expanded ? "アプリごとの音量を閉じる" : "アプリごとの音量を開く")
    }

    /// 消音はアイコンとその周囲を押して切り替える。名前は押しても反応しない。
    private func muteButton(_ name: String, muted: Bool, action: @escaping () -> Void,
                            @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 2) {
            Button(action: action) {
                icon()
                    .opacity(muted ? 0.4 : 1)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(muted ? Color.red.opacity(0.22) : .clear))
                    .overlay {
                        if muted {
                            Capsule().fill(Color.red).frame(width: 2, height: 20).rotationEffect(.degrees(-45))
                        }
                    }
                    .frame(width: 28, height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(muted ? "消音を解除" : "消音")
            .accessibilityLabel("\(name)を\(muted ? "消音解除" : "消音")")
            Text(name)
                .lineLimit(1)
                .foregroundStyle(muted ? Color.secondary : Color.primary)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var masterRow: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                muteButton("全体", muted: store.masterMuted, action: { state.sound.toggleMasterMute() }) {
                    Image(systemName: "speaker.wave.2.fill")
                }
                if let volume = store.masterVolume { percent(store.masterMuted ? nil : volume) }
                if processing { expandButton }
            }
            if let volume = store.masterVolume {
                VolumeSlider(value: volume, muted: store.masterMuted, label: "全体の音量") { state.sound.setMasterVolume($0) }
            } else {
                Text("この出力先は調整できません").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private var apps: some View {
        if store.apps.isEmpty {
            Text("再生中のアプリはありません")
                .font(.system(size: 10)).foregroundStyle(.secondary).padding(.vertical, 3)
        } else {
            let rows = VStack(spacing: 0) { ForEach(store.apps) { appRow($0) } }
            if store.apps.count > Self.visibleRows {
                ScrollView { rows }.frame(height: Self.appRowHeight * CGFloat(Self.visibleRows))
            } else {
                rows
            }
        }
    }

    private func appRow(_ app: SoundAppRow) -> some View {
        let setting = sound.setting(for: app.id)
        let volume = setting?.volume ?? 1
        let muted = setting?.muted ?? false
        return VStack(spacing: 2) {
            HStack(spacing: 5) {
                muteButton(app.name, muted: muted, action: {
                    state.updateAppSound(app.id, name: app.name) { $0.muted.toggle() }
                }) {
                    SoundAppIcon(bundlePath: app.bundlePath)
                }
                percent(muted ? nil : volume)
                // 全体音量の行と数値の位置をそろえる。
                Color.clear.frame(width: Self.chevronWidth, height: 1)
            }
            VolumeSlider(value: volume, maxValue: AppSoundSetting.maxVolume, muted: muted, label: "\(app.name)の音量") { value in
                state.updateAppSound(app.id, name: app.name) {
                    // 100% の近くは吸い付かせ、加工なしに戻しやすくする。
                    $0.volume = abs(value - 1) < 0.04 ? 1 : value
                    $0.muted = false
                }
            }
        }
        .font(.system(size: 11))
        .frame(height: Self.appRowHeight, alignment: .top)
    }

    private func percent(_ value: Double?) -> some View {
        Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "消音")
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 34, alignment: .trailing)
    }

    private static let offID = "off"
    private static let animation = Animation.easeInOut(duration: 0.22)

    /// 有効でも全帯域が 0 dB なら音は変わらないので、オフとして見せる。
    private var equalizing: Bool { sound.eqEnabled && sound.gains != Equalizer.flat }

    private var modeName: String {
        equalizing ? (sound.matchingPreset?.name ?? "カスタム") : "オフ"
    }

    /// 普段は現在のモードの1行。押すと有効にしてタイルを開き、選ぶと1行に戻る。
    private var equalizer: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(Self.animation) {
                    if !choosingPreset && sound.gains != Equalizer.flat { state.config.sound.eqEnabled = true }
                    choosingPreset.toggle()
                }
            } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.vertical.3").frame(width: 28)
                        Text("イコライザ").fontWeight(.semibold).padding(.leading, -3)
                        Spacer(minLength: 0)
                        Text(modeName)
                            .foregroundStyle(equalizing ? Color.accentColor : Color.secondary)
                        Image(systemName: choosingPreset ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.chevronWidth)
                    }
                    .frame(height: Self.rowHeight)
                    // オフの間は目盛りを出さず、1行にする。
                    EQMeter(gains: sound.gains, active: true, width: nil)
                        .padding(.top, 2)
                        .modifier(Reveal(progress: equalizing ? 1 : 0))
                }
                .font(.system(size: 11))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("イコライザ \(modeName)")
            EQPresetTiles(
                presets: [EQPreset(id: Self.offID, name: "オフ", gains: Equalizer.flat)] + sound.presets,
                selectedID: equalizing ? sound.matchingPreset?.id : Self.offID,
                columns: 3
            ) { preset in
                withAnimation(Self.animation) {
                    if preset.id == Self.offID {
                        state.config.sound.eqEnabled = false
                    } else {
                        state.selectPreset(preset)
                    }
                    choosingPreset = false
                }
            }
            .padding(.top, 5)
            .modifier(Reveal(progress: choosingPreset ? 1 : 0))
        }
    }
}
