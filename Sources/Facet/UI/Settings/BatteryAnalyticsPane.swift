import SwiftUI

struct BatteryAnalyticsPane: View {
    let state: AppState
    @ObservedObject var telemetry: LiveTelemetryStore
    @ObservedObject var analytics: PowerAnalyticsStore

    var body: some View {
        Form {
            Section {
                BatterySectionView(
                    battery: telemetry.snapshot.battery,
                    samples: state.batteryHistory.samples,
                    filledBuckets: telemetry.filledBatteryBuckets,
                    screenOnHours: telemetry.screenOnHours,
                    summary: analytics.batterySummary,
                    slopeStats: analytics.batterySlopeStats,
                    idleReport: analytics.batteryIdleReport,
                    preventers: analytics.sleepPreventers,
                    sleepDiagnosis: analytics.sleepDiagnosis,
                    sleepDiagnosisRunning: analytics.sleepDiagnosisRunning,
                    onRunSleepDiagnosis: { state.runSleepDiagnosis() },
                    now: telemetry.snapshot.date
                )
            } header: {
                HStack(spacing: 8) {
                    Text("バッテリーと24時間履歴")
                    Spacer()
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
                AppPowerRateSectionView(
                    powerRates: analytics.appPowerRates,
                    batteryCapacityWh: telemetry.snapshot.battery?.nominalCapacityWh,
                    windowHours: $analytics.energyWindowHours,
                    compact: false
                )
            } header: {
                Text("アプリの電力効率（時間あたりの消費）")
            }

            Section {
                AppEnergySectionView(
                    items: analytics.appEnergyItems,
                    idleReport: analytics.idleDrainReport,
                    windowHours: $analytics.energyWindowHours
                )
            } header: {
                Text("アプリ別の消費とスリープ中稼働")
            }
        }
        .formStyle(.grouped)
    }
}
