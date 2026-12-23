import SwiftUI
import MonitorCore

struct SleepStatusBarView: View {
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
