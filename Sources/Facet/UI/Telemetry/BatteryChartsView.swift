import SwiftUI
import Charts
import MonitorCore

/// Self-contained 24h Battery Bar Chart with isolated hover `@State`,
/// preventing pointer hover from re-evaluating sibling charts, KPIs, or parent forms.
struct BatteryHistoryChartCard<TrailingHeader: View>: View {
    let buckets: [BatteryBucket]
    let available: Bool
    let slopeStats: BatteryDrainSlopeStats
    let startDate: Date
    let endDate: Date
    var chartHeight: CGFloat = 88
    var spacing: CGFloat = 6
    @ViewBuilder let trailingHeader: () -> TrailingHeader

    @State private var hoveredBucket: BatteryBucket?

    var body: some View {
        let visibleBuckets = buckets.filter { $0.start >= startDate && $0.start < endDate }
        let xTicks = (0...4).map { startDate.addingTimeInterval(Double($0) * 21_600) }

        VStack(alignment: .leading, spacing: spacing) {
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
                trailingHeader()
            }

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
}

/// Self-contained 24h Screen-On Hourly Chart with isolated hover `@State`.
struct ScreenOnChartCard: View {
    let hours: [ScreenOnHourBucket]
    let startDate: Date
    let endDate: Date
    var chartHeight: CGFloat = 70
    var spacing: CGFloat = 6

    @State private var hoveredHour: ScreenOnHourBucket?

    var body: some View {
        let visibleHours = hours.filter { $0.hourStart >= startDate && $0.hourStart < endDate && $0.minutes >= 0.5 }
        let xTicks = (0...4).map { startDate.addingTimeInterval(Double($0) * 21_600) }

        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .firstTextBaseline) {
                if let hovered = hoveredHour {
                    Text(hoveredScreenDescription(hovered))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                } else {
                    Text("画面オンの使用状況")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let totalText = totalScreenOnText(visibleHours: visibleHours) {
                    Text(totalText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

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
            .frame(height: chartHeight)
        }
    }

    private func hoveredScreenDescription(_ hour: ScreenOnHourBucket) -> String {
        let end = hour.hourStart.addingTimeInterval(3600)
        return "\(TelemetryFormatting.timeHM(hour.hourStart))〜\(TelemetryFormatting.timeHM(end)) · 画面オン \(Int(hour.minutes.rounded()))分"
    }

    private func totalScreenOnText(visibleHours: [ScreenOnHourBucket]) -> String? {
        let total = visibleHours.reduce(0.0) { $0 + $1.minutes }
        guard total >= 1 else { return nil }
        return "過去24時間合計：\(TelemetryFormatting.duration(minutes: total))"
    }
}
