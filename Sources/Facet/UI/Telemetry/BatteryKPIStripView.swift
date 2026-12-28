import SwiftUI
import MonitorCore

struct BatteryKPIStripView: View {
    let battery: BatteryReading?
    let summary: BatterySummary
    let idleReport: IdleDrainReport

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            longevityStat(
                label: "推定残り時間",
                value: remainingTimeText,
                badge: nil,
                badgeColor: battery?.charging == true ? .green : .secondary,
                detail: powerStateDetail
            )
            Divider().frame(height: 44).padding(.horizontal, 10)
            longevityStat(
                label: "画面オフ中の減少",
                value: sleepDrainKPI.value,
                badge: sleepDrainKPI.badge,
                badgeColor: sleepDrainKPI.badgeColor,
                detail: sleepDrainKPI.detail
            )
            Divider().frame(height: 44).padding(.horizontal, 10)
            longevityStat(
                label: "最大容量（健康度）",
                value: battery?.healthPercent.map { String(format: "%.0f%%", $0) } ?? "—",
                badge: battery?.cycleCount.map { "\($0)回" },
                badgeColor: .secondary,
                detail: capacityDetailText
            )
            Divider().frame(height: 44).padding(.horizontal, 10)
            longevityStat(
                label: "バッテリー温度",
                value: battery?.temperatureC.map { String(format: "%.1f°C", $0) } ?? "—",
                badge: tempBadge.label,
                badgeColor: tempBadge.color,
                detail: tempDetailText
            )
        }
        .padding(.vertical, 2)
    }

    private var sleepDrainKPI: (value: String, badge: String?, badgeColor: Color, detail: String) {
        if let worst = idleReport.worstStretch, let drain = worst.drainPercent, let rate = worst.drainPerHour {
            let rating: (label: String, color: Color) = {
                if worst.isAnomalous { return ("やや高め", .orange) }
                if worst.uncertainDrop { return ("判定保留", .secondary) }
                if rate <= 0.5 { return ("良好", .green) }
                return ("標準", .blue)
            }()
            let durStr = TelemetryFormatting.compactHours(worst.durationHours)
            return (
                "-\(drain)%",
                rating.label,
                rating.color,
                String(format: "%@ · %.2f%%/時", durStr, rate)
            )
        }
        if let pct = summary.sleepDrainPercent {
            let badgeColor: Color = summary.sleepRatingLabel == "判定保留" ? .secondary : summary.sleepRatingLabel == "良好"
                ? .green
                : (summary.sleepRatingLabel == "標準" ? .blue : .orange)
            let detail: String
            if let hrs = summary.sleepDurationHours, let rate = summary.sleepDrainPerHour {
                detail = String(format: "%@ · %.2f%%/時", TelemetryFormatting.compactHours(hrs), rate)
            } else {
                detail = "スリープ履歴あり"
            }
            return ("-\(pct)%", summary.sleepRatingLabel, badgeColor, detail)
        }
        return ("—", nil, .secondary, "スリープ履歴なし")
    }

    private func longevityStat(label: String, value: String, badge: String?, badgeColor: Color, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(badgeColor)
                        .lineLimit(1)
                }
            }
            Text(detail.isEmpty ? " " : detail)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var remainingTimeText: String {
        guard let b = battery else { return "電源接続" }
        if let mins = b.timeRemainingMinutes, mins > 0 {
            let h = mins / 60
            let m = mins % 60
            if b.charging {
                return h > 0 ? "満充電 \(h):\(String(format: "%02d", m))" : "満充電 \(m)分"
            }
            return h > 0 ? "約 \(h)時間\(m)分" : "約 \(m)分"
        }
        if b.charging { return "充電中" }
        if b.pluggedIn { return "電源接続" }
        return "計算中…"
    }

    private var powerStateDetail: String {
        guard let b = battery else { return "デスクトップ" }
        if let w = b.powerWatts {
            return String(format: "消費 %.1f W", w)
        }
        return b.pluggedIn ? "ACアダプタ" : "バッテリー駆動"
    }

    private var capacityDetailText: String {
        if let n = battery?.nominalCapacityMah, let d = battery?.designCapacityMah {
            return "\(n) / \(d) mAh"
        }
        return ""
    }

    private var tempBadge: (label: String?, color: Color) {
        guard let t = battery?.temperatureC else { return (nil, .secondary) }
        if t < 35.0 { return ("適正", .green) }
        if t < 40.0 { return ("やや温", .orange) }
        return ("高温", .red)
    }

    private var tempDetailText: String {
        if let avg = battery?.averageTemperatureC, let mx = battery?.maxTemperatureC {
            return String(format: "平均 %.1f° · 最大 %.0f°", avg, mx)
        }
        return ""
    }
}
