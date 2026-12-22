import SwiftUI
import MonitorCore

/// Section 4: Per-App Energy & Usage Card supporting both overall ("すべて") and
/// screen-off / sleep culprit ("待機中") views in one clean space.
struct AppEnergySectionView: View {
    enum Mode: String, CaseIterable {
        case all = "すべて"
        case idle = "待機中"
    }

    let items: [AppEnergyItem]
    let idleReport: IdleDrainReport
    @Binding var windowHours: Double

    @State private var mode: Mode = .all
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
                .frame(width: 126)

                if mode == .idle && idleReport.totalIdleHours > 0 {
                    Text("待機合計 \(TelemetryFormatting.compactHours(idleReport.totalIdleHours))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Picker("", selection: $windowHours) {
                    Text("12時間").tag(12.0)
                    Text("24時間").tag(24.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 118)
            }

            switch mode {
            case .all:
                allAppsContent
            case .idle:
                idleCulpritsContent
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - "すべて" Mode (Foreground Usage + Energy Share)

    @ViewBuilder
    private var allAppsContent: some View {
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
                        isWarningTag: item.hasNotableIdleActivity,
                        sharePercent: item.sharePercent,
                        subtitle: allModeDurationText(item),
                        tooltip: allModeTooltip(item)
                    )

                    if idx < visible.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }

            footerRow(totalCount: items.count, caption: "画面オン使用時間・消費割合（Powerlog 実測）")
        }
    }

    // MARK: - "待機中" Mode (Screen-Off / Sleep Culprits)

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
            }
            .padding(.vertical, 8)
        } else {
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
                        isWarningTag: isWarn,
                        sharePercent: culprit.sharePercent,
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
        isWarningTag: Bool,
        sharePercent: Double,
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
                        .foregroundStyle(isWarningTag ? Color.orange : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            (isWarningTag ? Color.orange.opacity(0.14) : Color.primary.opacity(0.06)),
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
                        .frame(width: max(3, g.size.width * CGFloat(min(1, sharePercent / 100.0))))
                }
            }
            .frame(width: 66, height: 5)

            VStack(alignment: .trailing, spacing: 0) {
                Text(String(format: "%.1f%%", sharePercent))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(subtitle)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 72, alignment: .trailing)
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

    // MARK: - Formatting Helpers

    private func allModeDurationText(_ item: AppEnergyItem) -> String {
        if item.foregroundSeconds >= 30 {
            return TelemetryFormatting.duration(seconds: item.foregroundSeconds)
        }
        return "バックグラウンド"
    }

    private func allModeTooltip(_ item: AppEnergyItem) -> String {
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

    private func idleModeTooltip(_ culprit: IdleCulpritItem) -> String {
        let cpu = TelemetryFormatting.duration(seconds: culprit.cpuSeconds)
        var text = "待機中のCPU稼働：\(cpu) / 消費：\(Int(culprit.energyJoules.rounded())) J"
        if culprit.idleWakeups >= 100 {
            text += " / 起床回数：\(TelemetryFormatting.integerCount(culprit.idleWakeups))回"
        }
        return text
    }
}
