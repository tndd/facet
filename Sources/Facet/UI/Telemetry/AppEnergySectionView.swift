import SwiftUI
import MonitorCore

/// Section 4: Per-App Energy, Power Efficiency ("消費ペース"), and Screen-Off Culprit ("待機中") Card.
struct AppEnergySectionView: View {
    enum Mode: String, CaseIterable {
        case total = "総消費"
        case rate = "消費ペース"
        case idle = "待機中"
    }

    enum RateFilter: String, CaseIterable {
        case all = "すべて"
        case browsers = "ブラウザ"
    }

    let items: [AppEnergyItem]
    let powerRates: [AppPowerRateItem]
    let idleReport: IdleDrainReport
    let batteryCapacityWh: Double?
    @Binding var windowHours: Double

    @State private var mode: Mode = .total
    @State private var rateFilter: RateFilter = .all
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Controls Header
            HStack(spacing: 8) {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)

                Spacer(minLength: 6)

                Picker("", selection: $windowHours) {
                    Text("12時間").tag(12.0)
                    Text("24時間").tag(24.0)
                    Text("48時間").tag(48.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 168)
            }

            switch mode {
            case .total:
                totalConsumptionContent
            case .rate:
                powerRateContent
            case .idle:
                idleCulpritsContent
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 1. "総消費" Mode (Foreground Usage + Energy Share)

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

    // MARK: - 2. "消費ペース" Mode (Foreground Average Watts Ranking)

    @ViewBuilder
    private var powerRateContent: some View {
        let hasBrowsers = powerRates.contains(where: \.isBrowser)
        let filtered = (rateFilter == .browsers && hasBrowsers)
            ? powerRates.filter(\.isBrowser)
            : powerRates

        HStack(spacing: 8) {
            Text("前面使用時の平均消費電力（W ＝ Wh/時）")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer()
            if hasBrowsers {
                HStack(spacing: 4) {
                    ForEach(RateFilter.allCases, id: \.self) { f in
                        let selected = (rateFilter == f)
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                rateFilter = f
                            }
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        if filtered.isEmpty {
            Text(rateFilter == .browsers
                ? "過去\(Int(windowHours))時間に3分以上前面使用したブラウザはありません。"
                : "過去\(Int(windowHours))時間に3分以上前面使用したアプリのデータを集計中です…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        } else {
            let maxW = max(0.35, filtered.map(\.watts).max() ?? 0.5)
            let visible = showAll ? filtered : Array(filtered.prefix(6))

            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                    let bandColor = colorForAppWatts(item.watts)
                    let frac = min(1.0, max(0.04, item.watts / maxW))

                    energyRow(
                        name: item.displayName,
                        appPath: item.appPath,
                        accentColor: bandColor,
                        tag: item.efficiencyBandLabel,
                        tagColor: item.watts >= 0.25 ? .orange : (item.watts < 0.10 ? .green : nil),
                        barFraction: frac,
                        primaryValue: String(format: "%.2f W", item.watts),
                        subtitle: "使用 \(TelemetryFormatting.duration(seconds: item.foregroundSeconds))",
                        tooltip: rateModeTooltip(item)
                    )

                    if idx < visible.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }

            footerRow(
                totalCount: filtered.count,
                initialLimit: 6,
                caption: "前面使用 3分以上のアプリが対象（背景稼働を分離した実使用ペース）"
            )
        }
    }

    // MARK: - 3. "待機中" Mode (Screen-Off / Sleep Culprits)

    @ViewBuilder
    private var idleCulpritsContent: some View {
        if idleReport.culprits.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                Text("過去\(Int(windowHours))時間の待機・スリープ中に目立った消費はありません")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                if idleReport.totalIdleHours > 0 {
                    Spacer()
                    Text("待機合計 \(TelemetryFormatting.compactHours(idleReport.totalIdleHours))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 8)
        } else {
            if idleReport.totalIdleHours > 0 {
                HStack {
                    Text("画面オフ・スリープ中の消費割合")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("待機合計 \(TelemetryFormatting.compactHours(idleReport.totalIdleHours))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            proportionalBar(shares: idleReport.culprits.prefix(4).map(\.sharePercent))

            let visible = showAll ? idleReport.culprits : Array(idleReport.culprits.prefix(4))
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, culprit in
                    let accent = idx < TelemetryPalette.appSeries.count
                        ? TelemetryPalette.appSeries[idx]
                        : Color.secondary
                    let isWarn = (culprit.tag == "高消費" || culprit.tag == "起床回数多")

                    energyRow(
                        name: culprit.displayName,
                        appPath: culprit.appPath,
                        accentColor: accent,
                        tag: culprit.tag,
                        tagColor: isWarn ? .orange : nil,
                        barFraction: min(1.0, culprit.sharePercent / 100.0),
                        primaryValue: String(format: "%.1f%%", culprit.sharePercent),
                        subtitle: "CPU \(TelemetryFormatting.duration(seconds: culprit.cpuSeconds))",
                        tooltip: idleModeTooltip(culprit)
                    )

                    if idx < visible.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }

            footerRow(totalCount: idleReport.culprits.count, caption: "画面オフ・スリープ中のバックグラウンド消費（プロセス含む）")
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
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help(tooltip)
    }

    private func footerRow(totalCount: Int, initialLimit: Int = 4, caption: String) -> some View {
        HStack {
            Text(caption)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            if totalCount > initialLimit {
                Button(showAll ? "上位\(initialLimit)件に戻す" : "さらに表示（全\(totalCount)件）") {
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

    // MARK: - Formatting & Colors

    private func colorForAppWatts(_ watts: Double) -> Color {
        if watts < 0.10 { return TelemetryPalette.pwrLow }
        if watts < 0.25 { return TelemetryPalette.pLow }
        if watts < 0.45 { return TelemetryPalette.pwrHigh }
        return TelemetryPalette.pwrHot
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
            text += "（うち待機中 \(Int(item.idleEnergyJoules.rounded())) J）"
        }
        return text
    }

    private func rateModeTooltip(_ item: AppPowerRateItem) -> String {
        let fg = TelemetryFormatting.duration(seconds: item.foregroundSeconds)
        let wStr = String(format: "%.2f W", item.watts)
        let pctStr: String
        if let pctPerHr = item.batteryPercentPerHour(capacityWh: batteryCapacityWh) {
            pctStr = String(format: "（バッテリー換算 約%.1f%%/時）", pctPerHr)
        } else {
            pctStr = ""
        }
        let cpuPct = Int(item.cpuLoadPercent.rounded())
        return "使用中の平均消費：\(wStr)\(pctStr) / 前面使用：\(fg) / CPU負荷：\(cpuPct)% / 前面消費：\(Int(item.foregroundEnergyJoules.rounded())) J"
    }

    private func idleModeTooltip(_ culprit: IdleCulpritItem) -> String {
        let cpu = TelemetryFormatting.duration(seconds: culprit.cpuSeconds)
        var text = "待機中のCPU稼働：\(cpu) / 消費：\(Int(culprit.energyJoules.rounded())) J"
        if culprit.idleWakeups >= 100 {
            text += " / 起床回数：\(TelemetryFormatting.integerCount(culprit.idleWakeups))回"
        }
        return text
    }
}
