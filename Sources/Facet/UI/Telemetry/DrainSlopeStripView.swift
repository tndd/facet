import SwiftUI
import MonitorCore

struct DrainSlopeStripView: View {
    let slopeStats: BatteryDrainSlopeStats
    var compact: Bool = false

    var body: some View {
        if let rate = slopeStats.recentRatePerHour {
            let meta = ratingMeta(slopeStats.rating)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(slopeStats.isLiveSession ? "現在の減り勾配" : "直近の減り勾配")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(String(format: "-%.1f%%/時", rate))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        if let label = meta.label {
                            Text(label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(meta.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(meta.color.opacity(0.14), in: Capsule())
                        }
                        if let delta = slopeStats.deltaPercentVsMedian, abs(delta) >= 5 {
                            Text(delta > 0 ? "+\(delta)%" : "\(delta)%")
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(delta >= 20 ? meta.color : .secondary)
                        }
                    }

                    if !compact, let baselineText = baselineDetailText {
                        Text(baselineText)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 8)

                if let p25 = slopeStats.baselineP25,
                   let med = slopeStats.baselineMedian,
                   let p75 = slopeStats.baselineP75,
                   slopeStats.baselineWindowCount >= 6 {
                    VStack(alignment: .trailing, spacing: 2) {
                        PersonalSlopeRangeGauge(
                            current: rate,
                            p25: p25,
                            median: med,
                            p75: p75,
                            p90: slopeStats.baselineP90 ?? (p75 * 1.25),
                            dotColor: meta.color
                        )
                        .frame(width: compact ? 84 : 112, height: 10)

                        if compact {
                            Text(String(format: "通常 %.1f〜%.1f%%/時", p25, p75))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .help(slopeTooltip(rate: rate))
        }
    }

    private var baselineDetailText: String? {
        guard let p25 = slopeStats.baselineP25,
              let med = slopeStats.baselineMedian,
              let p75 = slopeStats.baselineP75,
              slopeStats.baselineWindowCount >= 6 else {
            return "過去30日の基準データを蓄積中です"
        }
        return String(format: "あなたの通常範囲 %.1f〜%.1f%%/時（30日中央値 %.1f%%/時 · %d区間）", p25, p75, med, slopeStats.baselineWindowCount)
    }

    private func slopeTooltip(rate: Double) -> String {
        var parts = [String(format: "直近のアクティブ放電勾配（最小二乗回帰）：-%.2f%%/時", rate)]
        if let p25 = slopeStats.baselineP25,
           let med = slopeStats.baselineMedian,
           let p75 = slopeStats.baselineP75,
           slopeStats.baselineWindowCount >= 6 {
            parts.append(String(format: "過去30日の中央値：%.2f%%/時（通常レンジ %.2f〜%.2f%%/時）", med, p25, p75))
        }
        return parts.joined(separator: " / ")
    }

    private func ratingMeta(_ rating: BatteryDrainSlopeStats.Rating?) -> (label: String?, color: Color) {
        switch rating {
        case .low:      return (rating?.rawValue, .green)
        case .normal:   return (rating?.rawValue, .blue)
        case .elevated: return (rating?.rawValue, .orange)
        case .high:     return (rating?.rawValue, .red)
        case nil:       return (nil, .secondary)
        }
    }
}

private struct PersonalSlopeRangeGauge: View {
    let current: Double
    let p25: Double
    let median: Double
    let p75: Double
    let p90: Double
    let dotColor: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let scaleMax = max(p90 * 1.35, current * 1.15, 10.0)
            let xP25 = w * CGFloat(min(1, max(0, p25 / scaleMax)))
            let xMed = w * CGFloat(min(1, max(0, median / scaleMax)))
            let xP75 = w * CGFloat(min(1, max(0, p75 / scaleMax)))
            let xCur = w * CGFloat(min(1, max(0, current / scaleMax)))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 4)
                    .position(x: w / 2, y: h / 2)

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.blue.opacity(0.26))
                    .frame(width: max(6, xP75 - xP25), height: 6)
                    .position(x: (xP25 + xP75) / 2, y: h / 2)

                Rectangle()
                    .fill(Color.primary.opacity(0.35))
                    .frame(width: 1, height: 8)
                    .position(x: xMed, y: h / 2)

                Circle()
                    .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
                    .shadow(color: dotColor.opacity(0.4), radius: 2)
                    .position(x: min(w - 4, max(4, xCur)), y: h / 2)
            }
        }
    }
}
