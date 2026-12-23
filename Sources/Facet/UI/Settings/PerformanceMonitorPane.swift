import SwiftUI

struct PerformanceMonitorPane: View {
    let state: AppState
    @ObservedObject var telemetry: LiveTelemetryStore
    @ObservedObject var analytics: PowerAnalyticsStore

    var body: some View {
        Form {
            Section {
                PerformanceTwinCardsView(
                    snapshot: telemetry.snapshot,
                    eHistory: telemetry.eCoreHistory,
                    pHistory: telemetry.pCoreHistory,
                    gpuHistory: telemetry.gpuHistory,
                    powerHistory: telemetry.powerHistory
                )
                .padding(.vertical, 2)
            } header: {
                HStack(spacing: 8) {
                    Text("パフォーマンス")
                    Spacer()
                    Text(performanceHeadline)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        state.refreshHeavyDashboardData(forcePowerlog: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("バッテリー履歴とアプリ別エネルギーを再集計")
                }
            }

            Section {
                MemoryPressureCardView(
                    snapshot: telemetry.snapshot,
                    topProcesses: telemetry.topMemoryProcesses
                )
            } header: {
                HStack {
                    Text("メモリ")
                    Spacer()
                    if telemetry.snapshot.memoryTotal > 0 {
                        Text("\(TelemetryFormatting.gb(telemetry.snapshot.memoryUsed)) / \(String(format: "%.0f GB", Double(telemetry.snapshot.memoryTotal) / 1_073_741_824))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                BatteryCompactSummaryCardView(
                    battery: telemetry.snapshot.battery,
                    samples: state.batteryHistory.samples,
                    filledBuckets: telemetry.filledBatteryBuckets,
                    screenOnHours: telemetry.screenOnHours,
                    slopeStats: analytics.batterySlopeStats,
                    now: telemetry.snapshot.date,
                    onOpenBatteryDetails: { state.selectedTab = .battery }
                )
            } header: {
                Text("バッテリー")
            }

            Section {
                AppPowerRateSectionView(
                    powerRates: analytics.appPowerRates,
                    batteryCapacityWh: telemetry.snapshot.battery?.nominalCapacityWh,
                    windowHours: $analytics.energyWindowHours,
                    compact: true,
                    onOpenDetails: { state.selectedTab = .battery }
                )
            } header: {
                Text("アプリの電力効率（時間あたりの消費）")
            }
        }
        .formStyle(.grouped)
    }

    private var performanceHeadline: String {
        if let p = telemetry.snapshot.cpuPerformance, p > 0.30, telemetry.snapshot.eCoreCount > 0 {
            return "高性能コアがブースト中"
        }
        if telemetry.snapshot.eCoreCount > 0 {
            return "省電力コア中心で静かに稼働中"
        }
        return telemetry.snapshot.chipName
    }
}
