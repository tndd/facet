import SwiftUI
import MonitorCore

/// Standalone Per-App Power Efficiency (average Watts while actively used) ranking section.
/// Renders in a concise top-4 summary mode on the Performance tab and full interactive mode on the Battery tab.
struct AppPowerRateSectionView: View {
    enum CategoryFilter: String, CaseIterable {
        case all = "すべて"
        case browsers = "ブラウザ"
    }

    enum SortOrder: String, CaseIterable {
        case heaviestFirst = "重い順"
        case lightestFirst = "省電力順"
    }

    let powerRates: [AppPowerRateItem]
    let batteryCapacityWh: Double?
    @Binding var windowHours: Double
    var compact: Bool = false
    var onOpenDetails: (() -> Void)? = nil

    @State private var filter: CategoryFilter = .all
    @State private var sortOrder: SortOrder = .heaviestFirst
    @State private var showAll = false

    var body: some View {
        let hasBrowsers = powerRates.contains(where: \.isBrowser)
        let baseFiltered = (filter == .browsers && hasBrowsers)
            ? powerRates.filter(\.isBrowser)
            : powerRates
        let ordered = sortOrder == .heaviestFirst
            ? baseFiltered.sorted { $0.watts > $1.watts }
            : baseFiltered.sorted { $0.watts < $1.watts }

        VStack(alignment: .leading, spacing: 10) {
            // Controls Header
            HStack(spacing: 8) {
                if hasBrowsers {
                    filterPills
                } else {
                    Text("前面使用時の平均消費電力（W ＝ Wh/時）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                if compact {
                    Text("過去\(Int(windowHours))時間")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if let onOpenDetails {
                        Button(action: onOpenDetails) {
                            HStack(spacing: 2) {
                                Text("詳細")
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.link)
                    }
                } else {
                    Picker("", selection: $sortOrder) {
                        ForEach(SortOrder.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 126)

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
            }

            if ordered.isEmpty {
                Text(filter == .browsers
                    ? "過去\(Int(windowHours))時間に3分以上前面使用したブラウザはありません。"
                    : "過去\(Int(windowHours))時間に3分以上前面使用したアプリのデータを集計中です…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                let maxW = max(0.35, ordered.map(\.watts).max() ?? 0.5)
                let initialLimit = compact ? 4 : 6
                let visible = (!compact && showAll) ? ordered : Array(ordered.prefix(initialLimit))

                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                        powerRateRow(item: item, maxWatts: maxW)
                        if idx < visible.count - 1 {
                            Divider().opacity(0.45)
                        }
                    }
                }

                HStack {
                    Text("前面使用 3分以上が対象（背景稼働を分離した時間あたりの実消費）")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if !compact && ordered.count > initialLimit {
                        Button(showAll ? "上位\(initialLimit)件に戻す" : "さらに表示（全\(ordered.count)件）") {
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
        }
        .padding(.vertical, 4)
    }

    private var filterPills: some View {
        HStack(spacing: 4) {
            ForEach(CategoryFilter.allCases, id: \.self) { f in
                let selected = (filter == f)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        filter = f
                    }
                } label: {
                    Text(f.rawValue)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func powerRateRow(item: AppPowerRateItem, maxWatts: Double) -> some View {
        let bandColor = colorForAppWatts(item.watts)
        let tagColor: Color? = item.watts >= 0.25 ? .orange : (item.watts < 0.10 ? .green : nil)
        let frac = min(1.0, max(0.04, item.watts / maxWatts))
        let pctPerHr = item.batteryPercentPerHour(capacityWh: batteryCapacityWh)

        return HStack(spacing: 10) {
            if let img = DashboardIconCache.shared.icon(forAppPath: item.appPath) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(bandColor.opacity(0.16))
                    Text(String(item.displayName.prefix(1)))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(bandColor)
                }
                .frame(width: 20, height: 20)
            }

            HStack(spacing: 6) {
                Text(item.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(item.efficiencyBandLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(tagColor ?? .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        (tagColor?.opacity(0.14) ?? Color.primary.opacity(0.06)),
                        in: Capsule()
                    )
            }

            Spacer(minLength: 8)

            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(bandColor)
                        .frame(width: max(3, g.size.width * CGFloat(frac)))
                }
            }
            .frame(width: compact ? 64 : 78, height: 5)

            VStack(alignment: .trailing, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%.2f W", item.watts))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if !compact, let pctPerHr {
                        Text(String(format: "約%.1f%%/時", pctPerHr))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(rowSubtitle(item, pctPerHr: compact ? pctPerHr : nil))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: compact ? 86 : 112, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help(tooltip(item, pctPerHr: pctPerHr))
    }

    private func rowSubtitle(_ item: AppPowerRateItem, pctPerHr: Double?) -> String {
        let dur = TelemetryFormatting.duration(seconds: item.foregroundSeconds)
        if let pctPerHr {
            return String(format: "%.1f%%/時 · %@", pctPerHr, dur)
        }
        return "使用 \(dur) · CPU \(Int(item.cpuLoadPercent.rounded()))%"
    }

    private func tooltip(_ item: AppPowerRateItem, pctPerHr: Double?) -> String {
        let fg = TelemetryFormatting.duration(seconds: item.foregroundSeconds)
        let wStr = String(format: "%.2f W", item.watts)
        let pctStr = pctPerHr.map { String(format: "（バッテリー換算 約%.1f%%/時）", $0) } ?? ""
        let cpuPct = Int(item.cpuLoadPercent.rounded())
        return "使用中の平均消費：\(wStr)\(pctStr) / 前面使用：\(fg) / CPU負荷：\(cpuPct)% / 前面消費：\(Int(item.foregroundEnergyJoules.rounded())) J"
    }

    private func colorForAppWatts(_ watts: Double) -> Color {
        if watts < 0.10 { return TelemetryPalette.pwrLow }
        if watts < 0.25 { return TelemetryPalette.pLow }
        if watts < 0.45 { return TelemetryPalette.pwrHigh }
        return TelemetryPalette.pwrHot
    }
}
