import SwiftUI
import MonitorCore

struct SleepStatusBarView: View {
    let idleReport: IdleDrainReport
    let preventers: [SleepPreventer]
    let sleepDiagnosis: SleepLogSummary?
    let sleepDiagnosisRunning: Bool
    let onRunSleepDiagnosis: () -> Void
    @Binding var isExpanded: Bool

    @State private var showAllIntervals = false
    @State private var hasRequestedLog = false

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
                        Text("過去\(Int(idleReport.windowHours))時間に30分以上の画面オフ区間はありません。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("画面オフ履歴 · 過去\(Int(idleReport.windowHours))時間（Powerlog）")
                            .font(.system(size: 11, weight: .medium))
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
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Divider().opacity(0.6)

                    HStack {
                        Text("スリープ履歴 · 過去7日間（pmset）")
                            .fontWeight(.medium)
                        Spacer()
                        Button(sleepDiagnosisRunning ? "取得中…" : sleepDiagnosis == nil ? "詳細ログを取得" : "ログを更新") {
                            hasRequestedLog = true
                            onRunSleepDiagnosis()
                        }
                        .buttonStyle(.link)
                        .disabled(sleepDiagnosisRunning)
                    }
                    .font(.system(size: 11))
                    if let diag = sleepDiagnosis {
                        sleepHistory(diag)
                    } else if hasRequestedLog && !sleepDiagnosisRunning {
                        Text("起床ログを取得できませんでした。再度お試しください。")
                            .font(.caption)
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

    private func sleepHistory(_ summary: SleepLogSummary) -> some View {
        let intervals = summary.intervals.reversed()
        return VStack(alignment: .leading, spacing: 6) {
            Text("一時起床（DarkWake）\(summary.darkWakeCount)回 · 完全起床 \(summary.fullWakeCount)回（電源接続中を含む）")
            if intervals.isEmpty {
                Text("バッテリー駆動で30分以上の完了したスリープ記録はありません。")
            } else {
                Text("バッテリー駆動で30分以上の区間です。画面オフ時とは測定時点が異なります。残量は整数のため、短い区間ほど毎時の値に誤差が出ます。")
                ForEach(Array(intervals.prefix(showAllIntervals ? intervals.count : 5)), id: \.start) { interval in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(TelemetryFormatting.monthDayTime(interval.start))〜\(TelemetryFormatting.monthDayTime(interval.end))")
                            Spacer()
                            Text("\(interval.startPercent)% → \(interval.endPercent)%")
                            Text(String(format: "%.2f%%/時", interval.drainPerHour))
                                .frame(minWidth: 64, alignment: .trailing)
                        }
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        let reasons = interval.darkWakeReasons.sorted {
                            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
                        }.map { "\($0.key) \($0.value)回" }.joined(separator: "・")
                        Text("一時起床 \(interval.darkWakeCount)回" + (reasons.isEmpty ? "" : "（\(reasons)）"))
                    }
                }
                if intervals.count > 5 {
                    Button(showAllIntervals ? "直近5件に戻す" : "全\(intervals.count)件を表示") {
                        showAllIntervals.toggle()
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var statusHeadline: String {
        if idleReport.hasAnomaly {
            return "画面オフ中に残量の低下や多くのバックグラウンド処理を検出しました"
        }
        if let longest = idleReport.longestStretch {
            let dur = TelemetryFormatting.compactHours(longest.durationHours)
            if let drain = longest.drainPercent {
                return "画面オフ中の消費（最長 \(dur) · \(drain)%減）"
            }
            return "画面オフ（最長 \(dur) · 残量変化は不明）"
        }
        return "画面オフ中の消費とスリープ履歴"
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
            return String(format: "%@ · %d%%減 · %.2f%%/時", dur, drain, rate)
        }
        return "\(dur) · 残量変化は不明"
    }
}
