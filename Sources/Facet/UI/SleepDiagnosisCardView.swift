import SwiftUI
import MonitorCore

/// Sleep diagnosis placed under the per-app energy breakdown: how much the
/// battery fell while idle (from the battery summary), who is preventing
/// sleep right now, and — on demand — what woke the machine in the last 24h.
struct SleepDiagnosisCardView: View {
    let summary: BatterySummary
    let preventers: [SleepPreventer]
    let diagnosis: SleepLogSummary?
    let isRunning: Bool
    let onRunDiagnosis: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            diagnosisRow(label: "放置時の減少", value: drainText)

            diagnosisRow(label: "スリープを妨げているもの", value: preventersText)
            if !preventers.isEmpty {
                ForEach(preventers) { p in
                    HStack(spacing: 6) {
                        Text(p.processName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        if let reason = p.reason {
                            Text(reason)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let held = p.heldSeconds {
                            Text(heldText(held))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.leading, 4)
                }
            }

            Divider()

            if let diagnosis {
                diagnosisRow(
                    label: "DarkWake（過去24時間）",
                    value: "\(diagnosis.darkWakeCount)回"
                )
                if !diagnosis.darkWakeReasons.isEmpty {
                    diagnosisRow(
                        label: "主な理由",
                        value: diagnosis.darkWakeReasons
                            .map { "\($0.label) \($0.count)回" }
                            .joined(separator: " · ")
                    )
                }
                if diagnosis.fullWakeCount > 0 {
                    diagnosisRow(label: "完全な起床", value: "\(diagnosis.fullWakeCount)回")
                }
                if !diagnosis.wakeRequesters.isEmpty {
                    diagnosisRow(
                        label: "起床要求",
                        value: diagnosis.wakeRequesters
                            .map { "\($0.process) \($0.count)件" }
                            .joined(separator: " · ")
                    )
                }
                if !diagnosis.intervals.isEmpty {
                    Divider()
                    ForEach(Array(diagnosis.intervals.suffix(5).reversed().enumerated()), id: \.offset) { _, interval in
                        HStack(alignment: .firstTextBaseline) {
                            Text(intervalLabel(interval))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(intervalValue(interval))
                                .font(.system(size: 12).monospacedDigit())
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                HStack {
                    Text("起床の履歴は未取得")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(isRunning ? "診断中…" : "診断する", action: onRunDiagnosis)
                        .controlSize(.small)
                        .disabled(isRunning)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var drainText: String {
        guard let pct = summary.sleepDrainPercent else { return "計測中" }
        var text = "-\(pct)%"
        if let hours = summary.sleepDurationHours {
            text += String(format: " · %.0f時間", hours)
        }
        if let perHour = summary.sleepDrainPerHour {
            text += String(format: " · 約%.2f%%/時", perHour)
        }
        return text
    }

    private var preventersText: String {
        preventers.isEmpty ? "なし" : "\(preventers.count)件"
    }

    private func heldText(_ seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%.1f時間", Double(seconds) / 3600)
        } else if seconds >= 60 {
            return "\(seconds / 60)分"
        }
        return "\(seconds)秒"
    }

    private static let intervalDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    private func intervalLabel(_ interval: SleepInterval) -> String {
        "\(Self.intervalDateFormatter.string(from: interval.start)) から"
    }

    private func intervalValue(_ interval: SleepInterval) -> String {
        let drain = interval.drainPercent
        let drainText = drain >= 0 ? "-\(drain)%" : "+\(-drain)%"
        return String(
            format: "%.1f時間 · %@ · %.2f%%/時",
            interval.durationHours, drainText, abs(interval.drainPerHour)
        )
    }

    private func diagnosisRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .lineLimit(1)
        }
    }
}
