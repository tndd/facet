import SwiftUI
import Charts
import MonitorCore

// MARK: - Shared Battery KPI Helper

private struct BatteryKPIStripView: View {
    let battery: BatteryReading?
    let summary: BatterySummary
    let idleReport: IdleDrainReport
    var showChargePercentInFirstColumn: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            longevityStat(
                label: showChargePercentInFirstColumn ? "残量・残り時間" : "推定残り時間",
                value: firstColumnValue,
                badge: firstColumnBadge,
                badgeColor: battery?.charging == true ? .green : .secondary,
                detail: powerStateDetail
            )
            Divider().frame(height: 44).padding(.horizontal, 10)
            longevityStat(
                label: "スリープ中の減少",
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

    private var firstColumnValue: String {
        if showChargePercentInFirstColumn, let b = battery {
            return "\(Int((b.level * 100).rounded()))%"
        }
        return remainingTimeText
    }

    private var firstColumnBadge: String? {
        guard showChargePercentInFirstColumn, let b = battery else { return nil }
        if let mins = b.timeRemainingMinutes, mins > 0 {
            let h = mins / 60
            let m = mins % 60
            if b.charging {
                return h > 0 ? "満充電 \(h):\(String(format: "%02d", m))" : "満充電 \(m)分"
            }
            return h > 0 ? "残 \(h)h\(m)m" : "残 \(m)m"
        }
        if b.charging { return "充電中" }
        if b.pluggedIn { return "AC接続" }
        return nil
    }

    private var sleepDrainKPI: (value: String, badge: String?, badgeColor: Color, detail: String) {
        if let worst = idleReport.worstStretch, let drain = worst.drainPercent, let rate = worst.drainPerHour {
            let rating: (label: String, color: Color) = {
                if worst.isAnomalous || rate > 1.2 { return ("やや高め", .orange) }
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
            let badgeColor: Color = summary.sleepRatingLabel == "良好"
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

// MARK: - Statistical Active Drain Slope Strip + Personal 30-Day Range Gauge

private struct DrainSlopeStripView: View {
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
        case .low:      return ("省電力", .green)
        case .normal:   return ("いつも並み", .blue)
        case .elevated: return ("やや速め", .orange)
        case .high:     return ("いつもより速い", .red)
        case nil:       return (nil, .secondary)
        }
    }
}

/// Tiny horizontal range bar showing where current drain slope sits inside the user's personal 30-day [P25..P75] band.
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
                // Full track
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 4)
                    .position(x: w / 2, y: h / 2)

                // Personal normal band (P25..P75)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.blue.opacity(0.26))
                    .frame(width: max(6, xP75 - xP25), height: 6)
                    .position(x: (xP25 + xP75) / 2, y: h / 2)

                // Median tick
                Rectangle()
                    .fill(Color.primary.opacity(0.35))
                    .frame(width: 1, height: 8)
                    .position(x: xMed, y: h / 2)

                // Current slope dot
                Circle()
                    .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
                    .shadow(color: dotColor.opacity(0.4), radius: 2)
                    .position(x: min(w - 4, max(4, xCur)), y: h / 2)
            }
        }
    }
}

// MARK: - Compact Battery Summary Card (for Performance Tab)

/// Concise overview card shown on the Performance tab: 4 KPIs + 24h green battery chart +
/// statistical drain slope + 1-line sleep status + jump link to full Battery tab.
struct BatteryCompactSummaryCardView: View {
    let battery: BatteryReading?
    let samples: [BatterySample]
    let summary: BatterySummary
    let slopeStats: BatteryDrainSlopeStats
    let idleReport: IdleDrainReport
    let preventers: [SleepPreventer]
    let now: Date
    let onOpenBatteryDetails: () -> Void

    @State private var hoveredBucket: BatteryBucket?

    var body: some View {
        let alignedEnd = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let alignedStart = alignedEnd - 86_400
        let startDate = Date(timeIntervalSince1970: alignedStart)
        let endDate = Date(timeIntervalSince1970: alignedEnd)
        let filledBuckets = BatteryHistory.bucketsFilled(samples, now: now)

        VStack(alignment: .leading, spacing: 10) {
            BatteryKPIStripView(
                battery: battery,
                summary: summary,
                idleReport: idleReport,
                showChargePercentInFirstColumn: true
            )

            Divider()

            // Green 24h Battery Bar Chart + Statistical Drain Slope
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let hovered = hoveredBucket {
                        Text(hoveredDescription(hovered))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("バッテリー残量（過去24時間）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let date = summary.lastChargedDate, let pct = summary.lastChargedPercent {
                        Text(TelemetryFormatting.lastCharged(date: date, percent: pct, now: now))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                BatteryHistorySwiftChart(
                    buckets: filledBuckets,
                    available: battery != nil,
                    startDate: startDate,
                    endDate: endDate,
                    chartHeight: 72,
                    hoveredBucket: $hoveredBucket
                )

                DrainSlopeStripView(slopeStats: slopeStats, compact: true)
            }

            Divider()

            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)

                Text(statusHeadline)
                    .font(.system(size: 11.5, weight: idleReport.hasAnomaly ? .semibold : .medium))
                    .foregroundStyle(idleReport.hasAnomaly ? .primary : .secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button(action: onOpenBatteryDetails) {
                    HStack(spacing: 2) {
                        Text("バッテリー詳細")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.link)
            }

            if !preventers.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text("スリープを抑制中：\(preventers.prefix(3).map(\.processName).joined(separator: "・"))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func hoveredDescription(_ bucket: BatteryBucket) -> String {
        let stateStr = bucket.charging ? "充電中" : (bucket.isSleep ? "スリープ中" : "使用中")
        let slopeSuffix: String
        if !bucket.charging && !bucket.isSleep, let s = slopeStats.localSlope(for: bucket.start) {
            slopeSuffix = String(format: " · -%.1f%%/時", s)
        } else {
            slopeSuffix = ""
        }
        return "\(TelemetryFormatting.timeHM(bucket.start)) · 残量 \(Int((bucket.level * 100).rounded()))%（\(stateStr)\(slopeSuffix)）"
    }

    private var statusDotColor: Color {
        if idleReport.hasAnomaly { return .orange }
        if idleReport.stretches.isEmpty { return .secondary.opacity(0.5) }
        return .green
    }

    private var statusHeadline: String {
        if idleReport.hasAnomaly {
            let topNames = idleReport.culprits.prefix(2).map(\.displayName)
            if !topNames.isEmpty {
                return "スリープ中に高い消費を検出：\(topNames.joined(separator: "・"))"
            }
            return "スリープ中に通常より多い消費を検出しました"
        }
        if let longest = idleReport.longestStretch {
            let dur = TelemetryFormatting.compactHours(longest.durationHours)
            if let drain = longest.drainPercent {
                return "スリープ中は安定しています（最長 \(dur) · -\(drain)%）"
            }
            return "スリープ中は安定しています（最長 \(dur)）"
        }
        return "スリープ中の消費を自動監視しています"
    }
}

// MARK: - Full Battery Section (for Battery Tab)

/// Detailed Battery section: 4 KPIs + Swift Charts 24h Battery & Screen-On graphs +
/// conclusion-first sleep status bar (expandable with per-stretch culprits & optional wake log).
struct BatterySectionView: View {
    let battery: BatteryReading?
    let samples: [BatterySample]
    let screenOnHours: [ScreenOnHourBucket]
    let summary: BatterySummary
    let slopeStats: BatteryDrainSlopeStats
    let idleReport: IdleDrainReport
    let preventers: [SleepPreventer]
    let sleepDiagnosis: SleepLogSummary?
    let sleepDiagnosisRunning: Bool
    let onRunSleepDiagnosis: () -> Void
    let now: Date

    @State private var hoveredBucket: BatteryBucket?
    @State private var hoveredScreenHour: ScreenOnHourBucket?
    @State private var showSleepDetails = false

    var body: some View {
        let alignedEnd = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let alignedStart = alignedEnd - 86_400
        let startDate = Date(timeIntervalSince1970: alignedStart)
        let endDate = Date(timeIntervalSince1970: alignedEnd)
        let filledBuckets = BatteryHistory.bucketsFilled(samples, now: now)

        VStack(alignment: .leading, spacing: 12) {
            BatteryKPIStripView(
                battery: battery,
                summary: summary,
                idleReport: idleReport,
                showChargePercentInFirstColumn: false
            )

            Divider()

            // 24h Battery Bar Chart (Swift Charts, Hour-Aligned)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let hovered = hoveredBucket {
                        Text(hoveredDescription(hovered))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("バッテリー残量（過去24時間）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let lastText = lastChargedText {
                        Text(lastText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                BatteryHistorySwiftChart(
                    buckets: filledBuckets,
                    available: battery != nil,
                    startDate: startDate,
                    endDate: endDate,
                    chartHeight: 88,
                    hoveredBucket: $hoveredBucket
                )

                HStack(spacing: 14) {
                    legendDot(color: .green, label: "使用中")
                    legendDot(color: .green.opacity(0.42), label: "スリープ中")
                    legendDot(color: .cyan.opacity(0.55), label: "充電中")
                    Spacer()
                    if let lvl = battery?.level {
                        Text("現在 \(Int((lvl * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if slopeStats.recentRatePerHour != nil {
                    DrainSlopeStripView(slopeStats: slopeStats, compact: false)
                        .padding(.top, 4)
                }
            }

            Divider()

            // Aligned 24h Screen-On Usage Chart (Swift Charts)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let sh = hoveredScreenHour {
                        Text(hoveredScreenDescription(sh))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("画面オンの使用状況")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let totalStr = totalScreenOnText(startTs: alignedStart, endTs: alignedEnd) {
                        Text(totalStr)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                ScreenOnSwiftChart(
                    hours: screenOnHours,
                    startDate: startDate,
                    endDate: endDate,
                    hoveredHour: $hoveredScreenHour
                )
            }

            Divider()

            // Integrated Conclusion-First Sleep Status Bar
            SleepStatusBarView(
                idleReport: idleReport,
                preventers: preventers,
                sleepDiagnosis: sleepDiagnosis,
                sleepDiagnosisRunning: sleepDiagnosisRunning,
                onRunSleepDiagnosis: onRunSleepDiagnosis,
                isExpanded: $showSleepDetails
            )
        }
        .padding(.vertical, 4)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var lastChargedText: String? {
        guard let date = summary.lastChargedDate, let pct = summary.lastChargedPercent else { return nil }
        return TelemetryFormatting.lastCharged(date: date, percent: pct, now: now)
    }

    private func hoveredDescription(_ bucket: BatteryBucket) -> String {
        let stateStr = bucket.charging ? "充電中" : (bucket.isSleep ? "スリープ中" : "使用中")
        let slopeSuffix: String
        if !bucket.charging && !bucket.isSleep, let s = slopeStats.localSlope(for: bucket.start) {
            slopeSuffix = String(format: " · -%.1f%%/時", s)
        } else {
            slopeSuffix = ""
        }
        return "\(TelemetryFormatting.timeHM(bucket.start)) · 残量 \(Int((bucket.level * 100).rounded()))%（\(stateStr)\(slopeSuffix)）"
    }

    private func hoveredScreenDescription(_ hour: ScreenOnHourBucket) -> String {
        let end = hour.hourStart.addingTimeInterval(3600)
        return "\(TelemetryFormatting.timeHM(hour.hourStart))〜\(TelemetryFormatting.timeHM(end)) · 画面オン \(Int(hour.minutes.rounded()))分"
    }

    private func totalScreenOnText(startTs: Double, endTs: Double) -> String? {
        let total = screenOnHours
            .filter { $0.hourStart.timeIntervalSince1970 >= startTs && $0.hourStart.timeIntervalSince1970 < endTs }
            .reduce(0.0) { $0 + $1.minutes }
        guard total >= 1 else { return nil }
        return "過去24時間合計：\(TelemetryFormatting.duration(minutes: total))"
    }
}

// MARK: - Swift Charts: 24h Battery Bar Chart

private struct BatteryHistorySwiftChart: View {
    let buckets: [BatteryBucket]
    let available: Bool
    let startDate: Date
    let endDate: Date
    var chartHeight: CGFloat = 88
    @Binding var hoveredBucket: BatteryBucket?

    var body: some View {
        let visibleBuckets = buckets.filter { $0.start >= startDate && $0.start < endDate }
        let xTicks = (0...4).map { startDate.addingTimeInterval(Double($0) * 21_600) }

        ZStack {
            Chart {
                ForEach(visibleBuckets, id: \.start) { bucket in
                    let barEnd = bucket.start.addingTimeInterval(780)
                    let isHovered = (hoveredBucket?.start == bucket.start)
                    let pct = bucket.level * 100.0

                    if bucket.charging {
                        RectangleMark(
                            xStart: .value("開始", bucket.start),
                            xEnd: .value("終了", bucket.start.addingTimeInterval(900)),
                            yStart: .value("下限", 0.0),
                            yEnd: .value("上限", 100.0)
                        )
                        .foregroundStyle(Color.cyan.opacity(0.11))
                    }

                    RectangleMark(
                        xStart: .value("開始", bucket.start),
                        xEnd: .value("終了", barEnd),
                        yStart: .value("下限", 0.0),
                        yEnd: .value("残量", max(1.5, pct))
                    )
                    .foregroundStyle(
                        bucket.charging
                            ? Color.green
                            : (bucket.isSleep
                                ? Color.green.opacity(isHovered ? 0.85 : 0.40)
                                : Color.green.opacity(isHovered ? 1.0 : 0.92))
                    )
                    .cornerRadius(1.2)
                }
            }
            .chartXScale(domain: startDate...endDate)
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)%")
                                .font(.system(size: 8.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 26, alignment: .trailing)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: xTicks) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel(centered: false) {
                        if let dt = value.as(Date.self) {
                            let isEnd = abs(dt.timeIntervalSince(endDate)) < 60
                            Text(isEnd ? "現在" : TelemetryFormatting.hourOnly(dt))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let pt):
                                guard let anchor = proxy.plotFrame else { hoveredBucket = nil; return }
                                let frame = geo[anchor]
                                let x = pt.x - frame.origin.x
                                guard x >= 0, x <= frame.width, pt.y >= frame.minY, pt.y <= frame.maxY,
                                      let hoveredDate = proxy.value(atX: x, as: Date.self) else {
                                    hoveredBucket = nil
                                    return
                                }
                                hoveredBucket = visibleBuckets.min {
                                    abs($0.start.timeIntervalSince(hoveredDate)) < abs($1.start.timeIntervalSince(hoveredDate))
                                }
                            case .ended:
                                hoveredBucket = nil
                            }
                        }
                }
            }

            if !available || visibleBuckets.isEmpty {
                Text(available ? "バッテリー履歴を読み込み中…" : "バッテリーなし")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: chartHeight)
    }
}

// MARK: - Swift Charts: 24h Screen-On Hourly Chart

private struct ScreenOnSwiftChart: View {
    let hours: [ScreenOnHourBucket]
    let startDate: Date
    let endDate: Date
    @Binding var hoveredHour: ScreenOnHourBucket?

    var body: some View {
        let visibleHours = hours.filter { $0.hourStart >= startDate && $0.hourStart < endDate && $0.minutes >= 0.5 }
        let xTicks = (0...4).map { startDate.addingTimeInterval(Double($0) * 21_600) }

        Chart {
            ForEach(visibleHours, id: \.hourStart) { item in
                let isHovered = (hoveredHour?.hourStart == item.hourStart)
                RectangleMark(
                    xStart: .value("開始", item.hourStart.addingTimeInterval(240)),
                    xEnd: .value("終了", item.hourStart.addingTimeInterval(3360)),
                    yStart: .value("下限", 0.0),
                    yEnd: .value("分", min(60.0, max(1.5, item.minutes)))
                )
                .foregroundStyle(Color.blue.opacity(isHovered ? 1.0 : 0.88))
                .cornerRadius(2.5)
            }
        }
        .chartXScale(domain: startDate...endDate)
        .chartYScale(domain: 0...60)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 30, 60]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let v = value.as(Int.self) {
                        Text("\(v)分")
                            .font(.system(size: 8.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 26, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: xTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel(centered: false) {
                    if let dt = value.as(Date.self) {
                        let isEnd = abs(dt.timeIntervalSince(endDate)) < 60
                        Text(isEnd ? "現在" : TelemetryFormatting.hourOnly(dt))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            guard let anchor = proxy.plotFrame else { hoveredHour = nil; return }
                            let frame = geo[anchor]
                            let x = pt.x - frame.origin.x
                            guard x >= 0, x <= frame.width, pt.y >= frame.minY, pt.y <= frame.maxY,
                                  let hoveredDate = proxy.value(atX: x, as: Date.self) else {
                                hoveredHour = nil
                                return
                            }
                            let slotTs = floor(hoveredDate.timeIntervalSince1970 / 3600.0) * 3600.0
                            let clampedTs = min(endDate.timeIntervalSince1970 - 3600, max(startDate.timeIntervalSince1970, slotTs))
                            hoveredHour = hours.first { abs($0.hourStart.timeIntervalSince1970 - clampedTs) < 1800 }
                                ?? ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: clampedTs), minutes: 0)
                        case .ended:
                            hoveredHour = nil
                        }
                    }
            }
        }
        .frame(height: 70)
    }
}

// MARK: - Integrated Compact Sleep Status Bar

private struct SleepStatusBarView: View {
    let idleReport: IdleDrainReport
    let preventers: [SleepPreventer]
    let sleepDiagnosis: SleepLogSummary?
    let sleepDiagnosisRunning: Bool
    let onRunSleepDiagnosis: () -> Void
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)

                Text(statusHeadline)
                    .font(.system(size: 11.5, weight: idleReport.hasAnomaly ? .semibold : .medium))
                    .foregroundStyle(idleReport.hasAnomaly ? .primary : .secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(isExpanded ? "閉じる" : "詳細")
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if !preventers.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text("スリープを抑制中：\(preventerSummary)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    if idleReport.stretches.isEmpty {
                        Text("過去24時間に30分以上のバッテリースリープ区間はありません。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(idleReport.stretches.prefix(5)) { stretch in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\(TelemetryFormatting.monthDayTime(stretch.start))〜\(TelemetryFormatting.timeHM(stretch.end))")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.primary)
                                    if stretch.isAnomalous {
                                        Text("高消費")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.14), in: Capsule())
                                    }
                                    Spacer()
                                    Text(stretchMetricText(stretch))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if !stretch.topCulprits.isEmpty {
                                    let names = stretch.topCulprits.prefix(3).map { c in
                                        "\(c.displayName)（CPU \(TelemetryFormatting.duration(seconds: c.cpuSeconds))）"
                                    }.joined(separator: " · ")
                                    Text("主な稼働：\(names)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Divider().opacity(0.6)

                    if let diag = sleepDiagnosis {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("システム起床ログ（過去24時間）")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("DarkWake \(diag.darkWakeCount)回 · 完全起床 \(diag.fullWakeCount)回")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if !diag.darkWakeReasons.isEmpty {
                                let reasons = diag.darkWakeReasons.map { "\($0.label) \($0.count)回" }.joined(separator: " · ")
                                Text("主な起床理由：\(reasons)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        HStack {
                            Text("システム起床ログ（DarkWake 等）も確認できます")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Button(sleepDiagnosisRunning ? "取得中…" : "詳細ログを取得", action: onRunSleepDiagnosis)
                                .buttonStyle(.link)
                                .font(.system(size: 10.5))
                                .disabled(sleepDiagnosisRunning)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var statusDotColor: Color {
        if idleReport.hasAnomaly { return .orange }
        if idleReport.stretches.isEmpty { return .secondary.opacity(0.5) }
        return .green
    }

    private var statusHeadline: String {
        if idleReport.hasAnomaly {
            let topNames = idleReport.culprits.prefix(2).map { item in
                item.cpuSeconds >= 60
                    ? "\(item.displayName)（CPU \(TelemetryFormatting.duration(seconds: item.cpuSeconds))）"
                    : item.displayName
            }
            if !topNames.isEmpty {
                return "スリープ中に高い消費を検出：\(topNames.joined(separator: "・"))"
            }
            return "スリープ中に通常より多いバッテリー消費を検出しました"
        }
        if let longest = idleReport.longestStretch {
            let dur = TelemetryFormatting.compactHours(longest.durationHours)
            if let drain = longest.drainPercent {
                return "スリープ中は安定しています（最長 \(dur) · -\(drain)%）"
            }
            return "スリープ中は安定しています（最長 \(dur)）"
        }
        return "スリープ中の消費を自動監視しています"
    }

    private var preventerSummary: String {
        preventers.prefix(3).map { p in
            if let held = p.heldSeconds, held >= 60 {
                return "\(p.processName)（\(TelemetryFormatting.heldDuration(seconds: held))）"
            }
            return p.processName
        }.joined(separator: "・")
    }

    private func stretchMetricText(_ stretch: IdleStretch) -> String {
        let dur = TelemetryFormatting.compactHours(stretch.durationHours)
        if let drain = stretch.drainPercent, let rate = stretch.drainPerHour {
            return String(format: "%@ · -%d%% · %.2f%%/時", dur, drain, rate)
        }
        return dur
    }
}
