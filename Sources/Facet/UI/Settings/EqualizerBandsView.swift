import FacetCore
import SwiftUI

/// 10 帯域の操作盤。つまみを結ぶ曲線で形を示し、上下の ± で 1 dB ずつ調整する。
struct EqualizerBandsView: View {
    @Environment(\.colorScheme) private var scheme
    let gains: [Double]
    let onChange: (_ band: Int, _ gain: Double) -> Void

    private static let trackHeight: CGFloat = 140
    private static let knob = CGSize(width: 18, height: 10)
    private static let scaleWidth: CGFloat = 26

    /// 0 dB を中央に置き、両端でもつまみがはみ出さない高さ。
    private static func position(_ gain: Double) -> CGFloat {
        let travel = trackHeight - knob.height
        return knob.height / 2 + (1 - CGFloat(gain / Equalizer.maxGain)) / 2 * travel
    }

    var body: some View {
        VStack(spacing: 6) {
            row { index in
                let gain = gains[index]
                Text(gain > 0 ? "+\(Int(gain))" : "\(Int(gain))")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(gain == 0 || scheme == .light ? Color.secondary : EQMeter.color(index))
            }
            row { step($0, by: 1) }
            HStack(spacing: 0) {
                scale
                ZStack {
                    curve
                    HStack(spacing: 0) {
                        ForEach(0..<Equalizer.bandCount, id: \.self) { track($0) }
                    }
                }
            }
            .frame(height: Self.trackHeight)
            row { step($0, by: -1) }
            row { index in
                Text(label(index))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .padding(.trailing, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(scheme == .dark
            ? Color(red: 0.137, green: 0.149, blue: 0.161) : Color.black.opacity(0.045)))
    }

    /// 目盛りの分だけ左を空けて、帯域を等幅に並べる。
    private func row(@ViewBuilder _ content: @escaping (Int) -> some View) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.scaleWidth, height: 1)
            ForEach(0..<Equalizer.bandCount, id: \.self) { content($0).frame(maxWidth: .infinity) }
        }
    }

    private var scale: some View {
        ZStack {
            ForEach([Equalizer.maxGain, 0, -Equalizer.maxGain], id: \.self) { gain in
                Text(gain > 0 ? "+\(Int(gain))" : "\(Int(gain))")
                    .position(x: Self.scaleWidth / 2, y: Self.position(gain))
            }
        }
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(.tertiary)
        .frame(width: Self.scaleWidth)
        .accessibilityHidden(true)
    }

    private var curve: some View {
        Canvas { context, size in
            let column = size.width / CGFloat(Equalizer.bandCount)
            let zero = Self.position(0)
            for gain in [Equalizer.maxGain, 6, 0, -6, -Equalizer.maxGain] {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: Self.position(gain)))
                line.addLine(to: CGPoint(x: size.width, y: Self.position(gain)))
                context.stroke(line, with: .color(.primary.opacity(gain == 0 ? 0.18 : 0.07)), lineWidth: 1)
            }
            let points = gains.enumerated().map {
                CGPoint(x: (CGFloat($0.offset) + 0.5) * column, y: Self.position($0.element))
            }
            guard let first = points.first, let last = points.last else { return }
            var path = Path()
            path.move(to: first)
            // 等間隔の単調三次補間。極値と平坦部だけ水平にし、それ以外は隣り合う傾きの調和平均を使う。
            let deltas = zip(points, points.dropFirst()).map { $1.y - $0.y }
            func tangent(_ i: Int) -> CGFloat {
                if i == 0 { return deltas[0] }
                if i == deltas.count { return deltas[i - 1] }
                let a = deltas[i - 1], b = deltas[i]
                return a * b > 0 ? 2 * a * b / (a + b) : 0
            }
            for i in deltas.indices {
                let from = points[i], to = points[i + 1]
                path.addCurve(to: to,
                              control1: CGPoint(x: from.x + column / 3, y: from.y + tangent(i) / 3),
                              control2: CGPoint(x: to.x - column / 3, y: to.y - tangent(i + 1) / 3))
            }
            var area = path
            area.addLine(to: CGPoint(x: last.x, y: zero))
            area.addLine(to: CGPoint(x: first.x, y: zero))
            area.closeSubpath()
            let colors = Gradient(colors: [EQMeter.color(0), EQMeter.color(Equalizer.bandCount - 1)])
            let shading = GraphicsContext.Shading.linearGradient(
                colors, startPoint: CGPoint(x: first.x, y: 0), endPoint: CGPoint(x: last.x, y: 0))
            context.drawLayer { layer in
                layer.opacity = 0.16
                layer.fill(area, with: shading)
            }
            context.stroke(path, with: shading, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .accessibilityHidden(true)
    }

    private func track(_ index: Int) -> some View {
        let gain = gains[index]
        return ZStack(alignment: .top) {
            Capsule().fill(Color.primary.opacity(0.08)).frame(width: 2)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white)
                .frame(width: Self.knob.width, height: Self.knob.height)
                .overlay(Capsule().fill(EQMeter.color(index)).frame(width: 10, height: 2))
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                .offset(y: Self.position(gain) - Self.knob.height / 2)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.trackHeight)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let travel = Self.trackHeight - Self.knob.height
            let ratio = 1 - 2 * Double((drag.location.y - Self.knob.height / 2) / travel)
            set(index, (ratio * Equalizer.maxGain).rounded())
        })
        .accessibilityElement()
        .accessibilityLabel("\(label(index))Hz")
        .accessibilityValue("\(Int(gain)) デシベル")
        .accessibilityAdjustableAction { set(index, gain + ($0 == .increment ? 1 : -1)) }
    }

    private func step(_ index: Int, by amount: Double) -> some View {
        Button { set(index, gains[index] + amount) } label: {
            Image(systemName: amount > 0 ? "plus" : "minus")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(0.09)))
                .contentShape(Circle().inset(by: -2))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .help("\(label(index))Hz を 1 dB \(amount > 0 ? "上げる" : "下げる")")
        .accessibilityLabel("\(label(index))Hz を\(amount > 0 ? "上げる" : "下げる")")
    }

    private func set(_ index: Int, _ gain: Double) {
        let clamped = max(-Equalizer.maxGain, min(Equalizer.maxGain, gain))
        if clamped != gains[index] { onChange(index, clamped) }
    }

    private func label(_ index: Int) -> String {
        let frequency = Equalizer.frequencies[index]
        return frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
    }
}
