import SwiftUI
import MonitorCore

// MARK: - Compact Battery Charts Card (for Performance Tab)

/// Concise charts-only battery card shown on the Performance tab:
/// 24h green Battery chart + 24h blue Screen-On chart, with a direct link to the full Battery tab.
struct BatteryCompactSummaryCardView: View {
    let battery: BatteryReading?
    let filledBuckets: [BatteryBucket]
    let screenOnHours: [ScreenOnHourBucket]
    let slopeStats: BatteryDrainSlopeStats
    let now: Date
    let onOpenBatteryDetails: () -> Void

    var body: some View {
        let alignedEnd = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let alignedStart = alignedEnd - 86_400
        let startDate = Date(timeIntervalSince1970: alignedStart)
        let endDate = Date(timeIntervalSince1970: alignedEnd)

        VStack(alignment: .leading, spacing: 10) {
            BatteryHistoryChartCard(
                buckets: filledBuckets,
                available: battery != nil,
                slopeStats: slopeStats,
                startDate: startDate,
                endDate: endDate,
                chartHeight: 74,
                spacing: 5
            ) {
                Button(action: onOpenBatteryDetails) {
                    HStack(spacing: 2) {
                        Text("バッテリー詳細")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if slopeStats.recentRatePerHour != nil {
                DrainSlopeStripView(slopeStats: slopeStats, compact: true)
            }

            ScreenOnChartCard(
                hours: screenOnHours,
                startDate: startDate,
                endDate: endDate,
                chartHeight: 58,
                spacing: 5
            )
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Full Battery Section (for Battery Tab)

/// Detailed Battery section: 4 KPIs + Swift Charts 24h Battery & Screen-On graphs +
/// conclusion-first sleep status bar (expandable with per-stretch culprits & optional wake log).
struct BatterySectionView: View {
    let battery: BatteryReading?
    let filledBuckets: [BatteryBucket]
    let screenOnHours: [ScreenOnHourBucket]
    let summary: BatterySummary
    let slopeStats: BatteryDrainSlopeStats
    let idleReport: IdleDrainReport
    let preventers: [SleepPreventer]
    let sleepDiagnosis: SleepLogSummary?
    let sleepDiagnosisRunning: Bool
    let onRunSleepDiagnosis: () -> Void
    let now: Date

    @State private var showSleepDetails = false

    var body: some View {
        let alignedEnd = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let alignedStart = alignedEnd - 86_400
        let startDate = Date(timeIntervalSince1970: alignedStart)
        let endDate = Date(timeIntervalSince1970: alignedEnd)

        VStack(alignment: .leading, spacing: 12) {
            BatteryKPIStripView(
                battery: battery,
                summary: summary,
                idleReport: idleReport
            )

            Divider()

            BatteryHistoryChartCard(
                buckets: filledBuckets,
                available: battery != nil,
                slopeStats: slopeStats,
                startDate: startDate,
                endDate: endDate,
                chartHeight: 88,
                spacing: 6
            ) {
                if let lastText = lastChargedText {
                    Text(lastText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 14) {
                legendDot(color: .green, label: "使用中")
                legendDot(color: Color.green.opacity(0.40), label: "スリープ中")
                legendDot(color: Color.cyan.opacity(0.32), label: "充電区間")
                Spacer()
                Text("カーソルを合わせて詳細表示")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            if slopeStats.recentRatePerHour != nil {
                DrainSlopeStripView(slopeStats: slopeStats, compact: false)
            }

            Divider()

            ScreenOnChartCard(
                hours: screenOnHours,
                startDate: startDate,
                endDate: endDate,
                chartHeight: 70,
                spacing: 6
            )

            Divider()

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
}
