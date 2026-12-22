import SwiftUI
import MonitorCore

/// Twin Performance Cards (4 Uniform Horizontal Bars + Single-Row Glow Dots).
struct PerformanceTwinCardsView: View {
    let snapshot: Snapshot
    let eHistory: [Double]    // 0...1
    let pHistory: [Double]    // 0...1
    let gpuHistory: [Double]  // 0...1
    let powerHistory: [Double] // Watts

    @Environment(\.colorScheme) private var colorScheme
    private let dotCount = 18

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            cpuCard
            gpuPowerCard
        }
    }

    private var cpuCard: some View {
        let totalPct = snapshot.cpu.map { Int(($0 * 100).rounded()) }
        let eNow = snapshot.cpuEfficiency ?? snapshot.cpu ?? 0
        let pNow = snapshot.cpuPerformance ?? snapshot.cpu ?? 0
        let chipLabel = snapshot.chipName.isEmpty ? "CPU" : "CPU（\(snapshot.chipName)）"

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(chipLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(totalPct.map { "合計 \($0)%" } ?? "—")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            if snapshot.eCoreCount > 0 && snapshot.pCoreCount > 0 {
                HardwarePulseMeterRow(
                    title: "高効率コア",
                    subtitle: "E · \(snapshot.eCoreCount)",
                    valueText: "\(Int((eNow * 100).rounded()))%",
                    barFraction: eNow,
                    history: eHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForEfficiency
                )
                HardwarePulseMeterRow(
                    title: "高性能コア",
                    subtitle: "P · \(snapshot.pCoreCount)",
                    valueText: "\(Int((pNow * 100).rounded()))%",
                    barFraction: pNow,
                    history: pHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForPerformance
                )
            } else {
                HardwarePulseMeterRow(
                    title: "CPU 負荷",
                    subtitle: snapshot.pCoreCount > 0 ? "\(snapshot.pCoreCount) コア" : nil,
                    valueText: "\(Int((pNow * 100).rounded()))%",
                    barFraction: pNow,
                    history: pHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForPerformance
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private var gpuPowerCard: some View {
        let gpuNow = snapshot.gpu ?? 0
        let pwrNow = snapshot.battery?.powerWatts
        let pwrVal = pwrNow ?? 0
        let pwrBand: String = {
            guard let w = pwrNow else { return "計測中" }
            if snapshot.battery?.charging == true { return "充電中" }
            if w < 6.0 { return "省電力" }
            if w < 11.0 { return "通常" }
            return "高負荷"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("グラフィックス ＆ 電力")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("直近36秒")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            HardwarePulseMeterRow(
                title: "GPU",
                subtitle: snapshot.chipName.isEmpty ? nil : snapshot.chipName,
                valueText: snapshot.gpu.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
                barFraction: gpuNow,
                history: gpuHistory,
                dotCount: dotCount,
                maxReference: 0.85,
                colorForValue: TelemetryPalette.colorForGPU
            )

            HardwarePulseMeterRow(
                title: "システム消費電力",
                subtitle: pwrBand,
                valueText: pwrNow.map { String(format: "%.1f W", $0) } ?? "—",
                barFraction: min(1.0, pwrVal / 20.0),
                history: powerHistory,
                dotCount: dotCount,
                maxReference: 18.0,
                colorForValue: TelemetryPalette.colorForPowerWatts
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private var cardSurface: some View {
        let isDark = colorScheme == .dark
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.025))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.07), lineWidth: 0.75)
            )
    }
}

/// Reusable horizontal bar (instant value) + 1-row luminous intensity/color dot strip (motion over time).
private struct HardwarePulseMeterRow: View {
    let title: String
    let subtitle: String?
    let valueText: String
    let barFraction: Double
    let history: [Double]
    let dotCount: Int
    let maxReference: Double
    let colorForValue: (Double) -> Color

    var body: some View {
        let latest = history.last ?? 0
        let barColor = colorForValue(latest)
        let padded = paddedHistory()

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Circle()
                    .fill(barColor)
                    .frame(width: 6.5, height: 6.5)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(valueText)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, barFraction)))))
                        .animation(.easeOut(duration: 0.35), value: barFraction)
                }
            }
            .frame(height: 6)

            HStack(spacing: 2.5) {
                ForEach(0..<dotCount, id: \.self) { idx in
                    let v = padded[idx]
                    let norm = maxReference > 0 ? min(1.0, max(0.0, v / maxReference)) : 0
                    let col = colorForValue(v)
                    let isLast = idx == dotCount - 1
                    let op = v <= 0.0001
                        ? 0.07
                        : min(1.0, 0.14 + pow(norm, 0.85) * (isLast ? 0.86 : 0.80))

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(v <= 0.0001 ? Color.primary.opacity(0.08) : col.opacity(op))
                        .frame(height: 8.5)
                        .shadow(
                            color: norm > 0.42 ? col.opacity(0.45 * norm) : .clear,
                            radius: norm > 0.42 ? 3.5 : 0
                        )
                }
            }
        }
    }

    private func paddedHistory() -> [Double] {
        if history.count >= dotCount {
            return Array(history.suffix(dotCount))
        }
        return Array(repeating: 0.0, count: dotCount - history.count) + history
    }
}
