import SwiftUI
import MonitorCore

/// Per-App Total Energy & Sleep-Time Culprit Card (shown on the Battery tab).
struct AppEnergySectionView: View {
    enum Mode: String, CaseIterable {
        case total = "総消費"
        case sleep = "画面オフ中"
    }

    let items: [AppEnergyItem]
    let idleReport: IdleDrainReport
    @Binding var windowHours: Double

    @State private var mode: Mode = .total
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 156)

                Spacer(minLength: 6)

                Picker("", selection: $windowHours) {
                    Text("12時間").tag(12.0)
                    Text("24時間").tag(24.0)
                    Text("48時間").tag(48.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 162)
            }

            switch mode {
            case .total:
                totalConsumptionContent
            case .sleep:
                sleepCulpritsContent
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 1. "総消費" Mode

    @ViewBuilder
    private var totalConsumptionContent: some View {
        if items.isEmpty {
            Text("アプリ別の消費と使用状況を集計中です…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        } else {
            proportionalBar(shares: items.prefix(4).map(\.sharePercent))

            let visible = showAll ? items : Array(items.prefix(4))
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                    let accent = idx < TelemetryPalette.appSeries.count
                        ? TelemetryPalette.appSeries[idx]
                        : Color.secondary

                    energyRow(
                        name: item.displayName,
                        appPath: item.appPath,
                        accentColor: accent,
                        tag: item.tag,
                        tagColor: item.hasNotableIdleActivity ? .orange : nil,
                        barFraction: min(1.0, item.sharePercent / 100.0),
                        primaryValue: String(format: "%.1f%%", item.sharePercent),
                        subtitle: totalModeDurationText(item),
                        tooltip: totalModeTooltip(item)
                    )

                    if idx < visible.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }

            footerRow(totalCount: items.count, caption: "画面オン使用時間・総消費割合（Powerlog 実測）")
        }
    }

    // MARK: - 2. "画面オフ中" Mode (Screen-Off / Sleep Culprits)

    @ViewBuilder
    private var sleepCulpritsContent: some View {
        if idleReport.culprits.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                Text(idleReport.stretches.isEmpty ? "対象となる30分以上の画面オフ記録がありません" : "表示対象のプロセスはありません")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                if idleReport.totalIdleHours > 0 {
                    Spacer()
                    Text("画面オフ合計 \(TelemetryFormatting.compactHours(idleReport.totalIdleHours))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 8)
        } else {
            if idleReport.totalIdleHours > 0 {
                HStack {
                    Text(String(format: "画面オフ中のプロセス推定消費量 · %.1f J", idleReport.totalIdleEnergyJoules))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("画面オフ合計 \(TelemetryFormatting.compactHours(idleReport.totalIdleHours))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            proportionalBar(shares: idleReport.culprits.prefix(4).map(\.sharePercent))

            if idleReport.culprits.contains(where: { $0.id.contains("com.apple.mobileassetd") }) {
                Text("mobileassetd は macOS のシステム用データを管理します。稼働記録だけでは、更新の有無や一時起床の原因は特定できません。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let visible = showAll ? idleReport.culprits : Array(idleReport.culprits.prefix(4))
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, culprit in
                    let accent = idx < TelemetryPalette.appSeries.count
                        ? TelemetryPalette.appSeries[idx]
                        : Color.secondary
                    let isWarn = (culprit.tag == "高消費" || culprit.tag == "CPU復帰多数")

                    energyRow(
                        name: culprit.displayName,
                        appPath: culprit.appPath,
                        accentColor: accent,
                        tag: culprit.tag,
                        tagColor: isWarn ? .orange : nil,
                        barFraction: min(1.0, culprit.sharePercent / 100.0),
                        primaryValue: String(format: "%.1f%%", culprit.sharePercent),
                        subtitle: String(format: "%.1f J", culprit.energyJoules) + " · CPU \(TelemetryFormatting.duration(seconds: culprit.cpuSeconds))",
                        tooltip: sleepModeTooltip(culprit)
                    )

                    if idx < visible.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }

            footerRow(totalCount: idleReport.culprits.count, caption: "割合は集計したプロセスの推定消費量に占める比率です。バッテリー残量の減少率とは異なります。")
        }
    }

    // MARK: - Shared Row Components

    private func proportionalBar(shares: [Double]) -> some View {
        let sum = shares.reduce(0, +)
        let restPct = max(0, 100.0 - sum)

        return GeometryReader { geo in
            HStack(spacing: 1.5) {
                ForEach(Array(shares.enumerated()), id: \.offset) { idx, share in
                    let frac = max(0.015, share / 100.0)
                    Rectangle()
                        .fill(TelemetryPalette.appSeries[idx % TelemetryPalette.appSeries.count])
                        .frame(width: max(4, geo.size.width * CGFloat(frac)))
                }
                if restPct > 0.5 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(maxWidth: .infinity)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 9)
    }

    private func energyRow(
        name: String,
        appPath: String?,
        accentColor: Color,
        tag: String?,
        tagColor: Color?,
        barFraction: Double,
        primaryValue: String,
        subtitle: String,
        tooltip: String
    ) -> some View {
        HStack(spacing: 10) {
            if let img = DashboardIconCache.shared.icon(forAppPath: appPath) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(accentColor.opacity(0.16))
                    Text(String(name.prefix(1)))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
                .frame(width: 20, height: 20)
            }

            HStack(spacing: 6) {
                Text(name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if let tag {
                    Text(tag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tagColor ?? .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            (tagColor?.opacity(0.14) ?? Color.primary.opacity(0.06)),
                            in: Capsule()
                        )
                }
            }

            Spacer(minLength: 8)

            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(accentColor)
                        .frame(width: max(3, g.size.width * CGFloat(min(1, max(0, barFraction)))))
                }
            }
            .frame(width: 66, height: 5)

            VStack(alignment: .trailing, spacing: 0) {
                Text(primaryValue)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(subtitle)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: mode == .sleep ? 112 : 76, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help(tooltip)
    }

    private func footerRow(totalCount: Int, caption: String) -> some View {
        HStack {
            Text(caption)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            if totalCount > 4 {
                Button(showAll ? "上位4件に戻す" : "さらに表示（全\(totalCount)件）") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showAll.toggle()
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
        }
        .padding(.top, 2)
    }

    private func totalModeDurationText(_ item: AppEnergyItem) -> String {
        if item.foregroundSeconds >= 30 {
            return TelemetryFormatting.duration(seconds: item.foregroundSeconds)
        }
        return "バックグラウンド"
    }

    private func totalModeTooltip(_ item: AppEnergyItem) -> String {
        let fg = item.foregroundSeconds >= 30
            ? TelemetryFormatting.duration(seconds: item.foregroundSeconds)
            : "なし（バックグラウンド動作）"
        let cpu = TelemetryFormatting.duration(seconds: item.cpuSeconds)
        var text = "画面オン使用：\(fg) / CPU実行：\(cpu) / 消費：\(Int(item.energyJoules.rounded())) J"
        if item.idleEnergyJoules >= 1.0 {
            text += "（うち画面オフ中 \(Int(item.idleEnergyJoules.rounded())) J）"
        }
        return text
    }

    private func sleepModeTooltip(_ culprit: IdleCulpritItem) -> String {
        let cpu = TelemetryFormatting.duration(seconds: culprit.cpuSeconds)
        var text = "画面オフ中のCPU稼働：\(cpu) / 推定消費：\(String(format: "%.1f", culprit.energyJoules)) J"
        if culprit.idleWakeups >= 100 {
            text += " / CPUのアイドル解除：\(TelemetryFormatting.integerCount(culprit.idleWakeups))回"
        }
        return text
    }
}
