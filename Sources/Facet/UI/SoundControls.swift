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
        if config.sound.selectedPresetID != preset.id, !confirmPresetChange() { return }
        config.sound.selectPreset(id: preset.id, discardingChanges: true)
    }

    func createPreset() {
        guard confirmPresetChange() else { return }
        config.sound.createPreset(discardingChanges: true)
    }

    private func confirmPresetChange() -> Bool {
        guard config.sound.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "イコライザの未保存の変更を破棄しますか？"
        alert.informativeText = "編集中の名前と帯域の調整が失われます。"
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\r"
        alert.addButton(withTitle: "破棄して続ける").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// すべてのアプリを OS の音量・出力先へ戻し、全体のイコライザを切る。
    func resetSound() {
        config.sound.resetApps()
        config.sound.eqEnabled = false
    }
}

/// EQ の形を LED 風の目盛りで示す。低音の青から高音の水色へ変え、`active` でなければ灰色にする。
struct EQMeter: View {
    let gains: [Double]
    let active: Bool
    /// nil なら置かれた場所の横幅いっぱいに広げる。
    var width: CGFloat? = 68
    var height: CGFloat = 18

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
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    static func color(_ band: Int) -> Color {
        Color(hue: (222 - Double(band) * 3.6) / 360, saturation: 0.68 - Double(band) * 0.02, brightness: 0.95)
    }
}

/// CPU などのメーターと同じ 5pt のバーで操作する音量スライダー。つまみは触れる間だけ出す。
struct VolumeSlider: View {
    let value: Double
    var maxValue: Double = 1
    var muted = false
    let label: String
    let onChange: (Double) -> Void
    @State private var hovering = false
    @GestureState private var dragging = false

    private static let track: CGFloat = 5
    private static let knob = CGSize(width: 3, height: 11)

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let filled = width * CGFloat(max(0, min(1, value / maxValue)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09)).frame(height: Self.track)
                if filled > 0 {
                    Capsule().fill(muted ? Color.secondary.opacity(0.5) : TelemetryPalette.sound)
                        .frame(width: max(Self.track, filled), height: Self.track)
                }
                Capsule().fill(Color.white)
                    .frame(width: Self.knob.width, height: Self.knob.height)
                    .shadow(color: .black.opacity(0.4), radius: 1)
                    .offset(x: max(0, min(width - Self.knob.width, filled - Self.knob.width / 2)))
                    .opacity(hovering || dragging ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: hovering || dragging)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -2))
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in onChange(max(0, min(1, Double(drag.location.x / width))) * maxValue) })
        }
        .frame(height: 10)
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
    /// 指定すると末尾に「新規追加」のタイルを置く。
    var onAdd: (() -> Void)?
    /// 平らな曲線でも、選択中なら色を付ける。
    var colorsFlat = false
    let onSelect: (EQPreset) -> Void

    /// どのタイルも列の幅いっぱいの同じ大きさにする。
    private static let contentHeight: CGFloat = 33

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
            ForEach(presets) { preset in
                let selected = preset.id == selectedID
                let tint = EQMeter.color(4)
                Button { onSelect(preset) } label: {
                    VStack(spacing: 4) {
                        EQMeter(gains: preset.gains, active: selected && (colorsFlat || preset.gains != Equalizer.flat), width: nil)
                        Text(preset.name)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.contentHeight)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? tint.opacity(0.18) : Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? tint : Color.primary.opacity(0.12), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if let onAdd { addTile(onAdd) }
        }
    }
}

extension EQPresetTiles {
    private func addTile(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(height: 18)
                Text("新規追加").font(.system(size: 10)).lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: Self.contentHeight)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SoundAppIcon: View {
    let bundlePath: String?
    var size: CGFloat = 15

    var body: some View {
        if let bundlePath, let icon = DashboardIconCache.shared.icon(forAppPath: bundlePath) {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").frame(width: size, height: size)
        }
    }
}

/// 全体の音量バーの置き場所。0 は見出しの右、1 は見出しの下いっぱい。
/// 見出しの文字に重ならないよう、先に下へ降ろしてから横に広げる。
private struct MasterBarPlacement: ViewModifier, Animatable {
    var progress: CGFloat
    let fullWidth: CGFloat
    /// 見出しの文字と数値を避ける、左右の空き。
    static let leading: CGFloat = 60
    static let trailing: CGFloat = 38

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func ease(_ value: CGFloat) -> CGFloat {
        let t = max(0, min(1, value))
        return t * t * (3 - 2 * t)
    }

    func body(content: Content) -> some View {
        let drop = ease(progress / 0.55)
        let spread = max(0, min(1, (progress - 0.45) / 0.55))
        content
            .frame(width: fullWidth - (Self.leading + Self.trailing) * (1 - spread))
            .offset(x: Self.leading * (1 - spread), y: 1.5 + 11.5 * drop)
    }
}

private enum SoundCardPart { case header, details, tiles }

private struct SoundCardHeightKey: PreferenceKey {
    static let defaultValue: [SoundCardPart: CGFloat] = [:]
    static func reduce(value: inout [SoundCardPart: CGFloat], nextValue: () -> [SoundCardPart: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// ポップオーバーのサウンド欄。行の寸法は下の CPU などのメーターに合わせる。
///
/// 開閉する部分は下側に置き、閉じていても並べたままにする。見える高さだけを置き場所（AppKit）が
/// 動かすので、開閉の途中で中身を並べ直さずに済む。
struct SoundPopoverCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: SoundStore
    /// 見せる高さと、隠れている部分も含めた高さ。上下の余白は含まない。
    let onHeightChange: (_ visible: CGFloat, _ full: CGFloat) -> Void
    /// アプリの音量からイコライザまでを開いているか。閉じると見出しとバーが1行に収まる。
    @AppStorage("facet.sound.detailsExpanded") private var expanded = false
    @State private var choosingPreset = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [SoundCardPart: CGFloat] = [:]

    private static let rowHeight: CGFloat = 25
    private static let headerHeight: CGFloat = 13
    private static let visibleRows = 5
    private static let iconWidth: CGFloat = 12
    /// 下の電池の要約と区切り線の位置をそろえる（カードの左端から 122pt）。
    private static let dividerX: CGFloat = 111
    private static let contentWidth = DashboardPopoverView.width - 20 - 22
    private static let animation = Animation.easeOut(duration: 0.15)

    private var sound: SoundConfig { state.config.sound }

    private var processing: Bool {
        guard #available(macOS 14.2, *) else { return false }
        return sound.enabled && store.permission == .authorized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                masterHeader
                    .contentShape(Rectangle())
                    .onTapGesture { expanded.toggle() }
                if let message = store.errorMessage {
                    Text(message).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2).padding(.top, 3)
                }
            }
            .modifier(Measured(part: .header))
            VStack(alignment: .leading, spacing: 0) {
                // 開いたときにバーが降りてくる場所。
                if store.masterVolume != nil { Color.clear.frame(height: Self.rowHeight - Self.headerHeight) }
                if processing {
                    apps
                    Rectangle().fill(Color(nsColor: .separatorColor.withAlphaComponent(0.26))).frame(height: 0.5)
                        .padding(.top, 3).padding(.bottom, 7)
                    equalizer
                } else if store.permission != .unavailable {
                    Button(store.permission == .denied ? "録音の許可を設定で確認" : "アプリ別の音量とEQを使う") {
                        state.setSoundEnabled(true)
                    }
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
            }
            .modifier(Measured(part: .details))
            .allowsHitTesting(expanded)
            .accessibilityHidden(!expanded)
            if processing {
                tiles
                    .modifier(Measured(part: .tiles))
                    .allowsHitTesting(showsTiles)
                    .accessibilityHidden(!showsTiles)
            }
        }
        .overlay(alignment: .topLeading) { masterBar }
        .padding(.horizontal, 11)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(SoundCardHeightKey.self) { next in
            heights = next
            report(next)
        }
        .onChange(of: expanded) { report(heights) }
        .onChange(of: choosingPreset) { report(heights) }
    }

    private var showsTiles: Bool { expanded && choosingPreset }

    private func report(_ heights: [SoundCardPart: CGFloat]) {
        let header = heights[.header] ?? 0, details = heights[.details] ?? 0, tiles = heights[.tiles] ?? 0
        onHeightChange(header + (expanded ? details : 0) + (showsTiles ? tiles : 0), header + details + tiles)
    }

    private struct Measured: ViewModifier {
        let part: SoundCardPart
        func body(content: Content) -> some View {
            content.background(GeometryReader { proxy in
                Color.clear.preference(key: SoundCardHeightKey.self, value: [part: proxy.size.height])
            })
        }
    }

    /// メーターと同じ形の見出し。左にアイコンと名前、右端に数値を置く。
    private func meterHeader(
        muteLabel: String, muted: Bool, value: String,
        onMute: @escaping () -> Void,
        @ViewBuilder icon: () -> some View,
        @ViewBuilder title: () -> some View
    ) -> some View {
        HStack(spacing: 5) {
            // 消音はアイコンとその周囲だけで切り替える。
            Button(action: onMute) {
                icon()
                    .opacity(muted ? 0.4 : 1)
                    .frame(width: Self.iconWidth, height: 13)
                    .overlay {
                        if muted {
                            Capsule().fill(Color.red).frame(width: 1.5, height: 14).rotationEffect(.degrees(-45))
                        }
                    }
                    .contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(.plain)
            .help(muted ? "消音を解除" : "消音")
            .accessibilityLabel("\(muteLabel)を\(muted ? "消音解除" : "消音")")
            title()
            Spacer(minLength: 0)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .font(.system(size: 10.5, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(muted ? Color.secondary : Color.primary)
        .frame(height: Self.headerHeight)
    }

    private func percent(_ value: Double, muted: Bool) -> String {
        muted ? "消音" : "\(Int((value * 100).rounded()))%"
    }

    private var masterHeader: some View {
        meterHeader(
            muteLabel: "全体", muted: store.masterMuted,
            value: store.masterVolume.map { percent($0, muted: store.masterMuted) } ?? "調整不可",
            onMute: { state.sound.toggleMasterMute() }
        ) {
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 9)).foregroundStyle(TelemetryPalette.sound)
        } title: {
            // 数値の位置を他の行とそろえるため、開閉の矢印は見出しの横に置く。
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text("音量")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        // AppStorage の変更は withAnimation が効かないので、値を指定して動かす。
                        .animation(Self.animation, value: expanded)
                }
                .contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(.plain)
            .help(expanded ? "サウンドを閉じる" : "サウンドを開く")
            .accessibilityLabel(expanded ? "サウンドを閉じる" : "サウンドを開く")
        }
    }

    @ViewBuilder private var masterBar: some View {
        if let volume = store.masterVolume {
            VolumeSlider(value: volume, muted: store.masterMuted, label: "全体の音量") { state.sound.setMasterVolume($0) }
                .modifier(MasterBarPlacement(progress: expanded ? 1 : 0, fullWidth: Self.contentWidth))
                // カードの高さと同じばねで動かす。
                .animation(reduceMotion ? nil : .interpolatingSpring(
                    mass: 1, stiffness: pow(HeightMotion.stiffness, 2), damping: 2 * HeightMotion.stiffness
                ), value: expanded)
        }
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
        return VStack(spacing: 0) {
            meterHeader(
                muteLabel: app.name, muted: muted, value: percent(volume, muted: muted),
                onMute: { state.updateAppSound(app.id, name: app.name) { $0.muted.toggle() } }
            ) {
                SoundAppIcon(bundlePath: app.bundlePath, size: Self.iconWidth)
            } title: {
                Text(app.name)
            }
            VolumeSlider(value: volume, maxValue: AppSoundSetting.maxVolume, muted: muted, label: "\(app.name)の音量") { value in
                state.updateAppSound(app.id, name: app.name) {
                    // 100% の近くは吸い付かせ、加工なしに戻しやすくする。
                    $0.volume = abs(value - 1) < 0.04 ? 1 : value
                    $0.muted = false
                }
            }
        }
        .frame(height: Self.rowHeight, alignment: .top)
    }

    /// 有効でも全帯域が 0 dB なら音は変わらないので、オフとして見せる。
    private var equalizing: Bool { sound.eqEnabled && sound.gains != Equalizer.flat }

    private var modeName: String {
        guard equalizing else { return "オフ" }
        return sound.hasUnsavedGains ? "カスタム" : sound.selectedPreset?.name ?? "カスタム"
    }

    private static let offID = "off"

    /// 左に見出しと現在のモード、右に LED。押すと下にタイルを開き、選ぶと閉じる。
    /// 文字の大きさは下の電池の要約に合わせる。オフは平坦な灰色の LED で示す。
    private var equalizer: some View {
        Button { choosingPreset.toggle() } label: {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("イコライザ")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(modeName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(equalizing ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(choosingPreset ? 180 : 0))
                            .animation(Self.animation, value: choosingPreset)
                    }
                }
                .frame(width: Self.dividerX - 8, alignment: .leading)
                Rectangle().fill(Color(nsColor: .separatorColor.withAlphaComponent(0.26)))
                    .frame(width: 0.5, height: 25)
                    .padding(.leading, 8)
                EQMeter(gains: equalizing ? sound.gains : Equalizer.flat, active: equalizing, width: nil, height: 24)
                    .padding(.leading, 9.5)
            }
            .frame(height: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("イコライザ \(modeName)")
        .accessibilityHint(choosingPreset ? "選択肢を閉じる" : "選択肢を開く")
    }

    private var tiles: some View {
        EQPresetTiles(
            presets: [EQPreset(id: Self.offID, name: "オフ", gains: Equalizer.flat)] + sound.presets,
            selectedID: equalizing ? sound.selectedPresetID : Self.offID,
            columns: 3
        ) { preset in
            if preset.id == Self.offID {
                state.config.sound.eqEnabled = false
            } else {
                state.selectPreset(preset)
            }
            choosingPreset = false
        }
        .padding(.top, 9)
    }
}
