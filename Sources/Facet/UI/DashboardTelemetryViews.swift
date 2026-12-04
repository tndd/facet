import SwiftUI
import AppKit
import MonitorCore

// MARK: - Approved Natural Hardware Color Palette

enum TelemetryPalette {
    static let eLow    = Color(red: 0.169, green: 0.702, blue: 0.753) // #2BB3C0 Soft Apple Teal
    static let eHigh   = Color(red: 0.055, green: 0.647, blue: 0.914) // #0EA5E9 Bright Sky
    static let pLow    = Color(red: 0.231, green: 0.510, blue: 0.965) // #3B82F6 Apple Blue
    static let pMid    = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B Warm Amber
    static let pHot    = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444 Coral Red
    static let gpuLow  = Color(red: 0.388, green: 0.400, blue: 0.945) // #6366F1 Calm Indigo
    static let gpuHigh = Color(red: 0.545, green: 0.361, blue: 0.965) // #8B5CF6 Luminous Violet
    static let pwrLow  = Color(red: 0.133, green: 0.773, blue: 0.545) // #22C58B Mint Emerald
    static let pwrMid  = Color(red: 0.220, green: 0.741, blue: 0.973) // #38BDF8 Sky
    static let pwrHigh = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B Amber
    static let pwrHot  = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444 Coral

    static let memApp   = Color(red: 0.878, green: 0.569, blue: 0.271) // #E09145 Warm Muted Amber
    static let memWired = Color(red: 0.612, green: 0.639, blue: 0.686) // #9CA3AF Pewter Gray
    static let memComp  = Color(red: 0.376, green: 0.647, blue: 0.980) // #60A5FA Soft Sky

    static let appSeries: [Color] = [
        Color(red: 0.231, green: 0.510, blue: 0.965), // #3B82F6
        Color(red: 0.169, green: 0.702, blue: 0.753), // #2BB3C0
        Color(red: 0.878, green: 0.569, blue: 0.271), // #E09145
        Color(red: 0.392, green: 0.455, blue: 0.545)  // #64748B
    ]

    static func colorForEfficiency(_ pct01: Double) -> Color {
        pct01 > 0.60 ? eHigh : eLow
    }

    static func colorForPerformance(_ pct01: Double) -> Color {
        if pct01 > 0.75 { return pHot }
        if pct01 > 0.45 { return pMid }
        return pLow
    }

    static func colorForGPU(_ pct01: Double) -> Color {
        pct01 > 0.55 ? gpuHigh : gpuLow
    }

    static func colorForPowerWatts(_ watts: Double) -> Color {
        if watts > 15.0 { return pwrHot }
        if watts > 10.0 { return pwrHigh }
        if watts > 6.0  { return pwrMid }
        return pwrLow
    }
}

// MARK: - Cached App Icon Lookup (zero disk thrashing on 2s redraws)

@MainActor
final class DashboardIconCache {
    static let shared = DashboardIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(forAppPath path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        if let hit = cache[path] { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 22, height: 22)
        cache[path] = img
        return img
    }
}

// MARK: - 1. Twin Performance Cards (4 Uniform Horizontal Bar + Single-Row Glow Dots)

struct PerformanceTwinCardsView: View {
    let snapshot: Snapshot
    let eHistory: [Double]    // 0...1
    let pHistory: [Double]    // 0...1
    let gpuHistory: [Double]  // 0...1
    let powerHistory: [Double] // Watts

    @Environment(\.colorScheme) private var colorScheme

    private let dotCount = 18

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            cpuCard
            gpuPowerCard
        }
    }

    private var cpuCard: some View {
        let totalPct = snapshot.cpu.map { Int(($0 * 100).rounded()) }
        let eNow = snapshot.cpuEfficiency ?? snapshot.cpu ?? 0
        let pNow = snapshot.cpuPerformance ?? snapshot.cpu ?? 0
        let chipLabel = snapshot.chipName.isEmpty ? "CPU" : "CPU（\(snapshot.chipName)）"

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(chipLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(totalPct.map { "合計 \($0)%" } ?? "—")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            if snapshot.eCoreCount > 0 && snapshot.pCoreCount > 0 {
                HardwarePulseMeterRow(
                    title: "高効率コア",
                    subtitle: "E · \(snapshot.eCoreCount)",
                    valueText: "\(Int((eNow * 100).rounded()))%",
                    barFraction: eNow,
                    history: eHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForEfficiency
                )
                HardwarePulseMeterRow(
                    title: "高性能コア",
                    subtitle: "P · \(snapshot.pCoreCount)",
                    valueText: "\(Int((pNow * 100).rounded()))%",
                    barFraction: pNow,
                    history: pHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForPerformance
                )
            } else {
                HardwarePulseMeterRow(
                    title: "CPU 負荷",
                    subtitle: snapshot.pCoreCount > 0 ? "\(snapshot.pCoreCount) コア" : nil,
                    valueText: "\(Int((pNow * 100).rounded()))%",
                    barFraction: pNow,
                    history: pHistory,
                    dotCount: dotCount,
                    maxReference: 0.85,
                    colorForValue: TelemetryPalette.colorForPerformance
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private var gpuPowerCard: some View {
        let gpuNow = snapshot.gpu ?? 0
        let pwrNow = snapshot.battery?.powerWatts
        let pwrVal = pwrNow ?? 0
        let pwrBand: String = {
            guard let w = pwrNow else { return "計測中" }
            if snapshot.battery?.charging == true { return "充電中" }
            if w < 6.0 { return "省電力" }
            if w < 11.0 { return "通常" }
            return "高負荷"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("グラフィックス ＆ 電力")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("直近36秒")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            HardwarePulseMeterRow(
                title: "GPU",
                subtitle: snapshot.chipName.isEmpty ? nil : snapshot.chipName,
                valueText: snapshot.gpu.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
                barFraction: gpuNow,
                history: gpuHistory,
                dotCount: dotCount,
                maxReference: 0.85,
                colorForValue: TelemetryPalette.colorForGPU
            )

            HardwarePulseMeterRow(
                title: "システム消費電力",
                subtitle: pwrBand,
                valueText: pwrNow.map { String(format: "%.1f W", $0) } ?? "—",
                barFraction: min(1.0, pwrVal / 20.0),
                history: powerHistory,
                dotCount: dotCount,
                maxReference: 18.0,
                colorForValue: TelemetryPalette.colorForPowerWatts
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private var cardSurface: some View {
        let isDark = colorScheme == .dark
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.025))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.07), lineWidth: 0.75)
            )
    }
}

/// Reusable horizontal bar (instant value) + 1-row luminous intensity/color dot strip (motion over time).
private struct HardwarePulseMeterRow: View {
    let title: String
    let subtitle: String?
    let valueText: String
    let barFraction: Double
    let history: [Double]
    let dotCount: Int
    let maxReference: Double
    let colorForValue: (Double) -> Color

    var body: some View {
        let latest = history.last ?? 0
        let barColor = colorForValue(latest)
        let padded = paddedHistory()

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Circle()
                    .fill(barColor)
                    .frame(width: 6.5, height: 6.5)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(valueText)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }

            // Instant Horizontal Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, barFraction)))))
                        .animation(.easeOut(duration: 0.35), value: barFraction)
                }
            }
            .frame(height: 6)

            // Single-Row Intensity/Color Glow Dot Strip
            HStack(spacing: 2.5) {
                ForEach(0..<dotCount, id: \.self) { idx in
                    let v = padded[idx]
                    let norm = maxReference > 0 ? min(1.0, max(0.0, v / maxReference)) : 0
                    let col = colorForValue(v)
                    let isLast = idx == dotCount - 1
                    let op = v <= 0.0001
                        ? 0.07
                        : min(1.0, 0.14 + pow(norm, 0.85) * (isLast ? 0.86 : 0.80))

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(v <= 0.0001 ? Color.primary.opacity(0.08) : col.opacity(op))
                        .frame(height: 8.5)
                        .shadow(
                            color: norm > 0.42 ? col.opacity(0.45 * norm) : .clear,
                            radius: norm > 0.42 ? 3.5 : 0
                        )
                }
            }
        }
    }

    private func paddedHistory() -> [Double] {
        if history.count >= dotCount {
            return Array(history.suffix(dotCount))
        }
        return Array(repeating: 0.0, count: dotCount - history.count) + history
    }
}

// MARK: - 2. Memory Card (Layout A: Semicircle Pressure Arc + Quiet Top Memory Processes)

struct MemoryPressureCardView: View {
    let snapshot: Snapshot
    let topProcesses: [TopMemoryProcess]

    var body: some View {
        let total = max(Double(snapshot.memoryTotal), 1)
        let appFrac = Double(snapshot.memoryApp) / total
        let wiredFrac = Double(snapshot.memoryWired) / total
        let compFrac = Double(snapshot.memoryCompressed) / total
        let usedPct = Int((Double(snapshot.memoryUsed) / total * 100).rounded())
        let freeBytes = snapshot.memoryTotal > snapshot.memoryUsed ? (snapshot.memoryTotal - snapshot.memoryUsed) : 0

        let pressureMeta: (label: String, color: Color) = {
            switch snapshot.memoryPressure {
            case 4:  return ("圧力 高", .red)
            case 2:  return ("圧力 注意", .orange)
            default: return ("圧力 正常", .green)
            }
        }()

        HStack(alignment: .top, spacing: 16) {
            // Left: Semicircle Arc + Breakdown
            HStack(spacing: 14) {
                ZStack(alignment: .bottom) {
                    SemicircleMemoryArc(
                        appFraction: appFrac,
                        wiredFraction: wiredFrac,
                        compressedFraction: compFrac
                    )
                    .frame(width: 96, height: 56)

                    VStack(spacing: 1) {
                        Text("\(usedPct)%")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(formatGB(snapshot.memoryUsed))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .offset(y: 2)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(pressureMeta.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(pressureMeta.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(pressureMeta.color.opacity(0.14), in: Capsule())
                        Text("空き \(formatGB(freeBytes))")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    memoryLegendRow(color: TelemetryPalette.memApp, label: "アプリ", value: formatGB(snapshot.memoryApp))
                    memoryLegendRow(color: TelemetryPalette.memWired, label: "確保", value: formatGB(snapshot.memoryWired))
                    memoryLegendRow(color: TelemetryPalette.memComp.opacity(0.8), label: "圧縮", value: formatGB(snapshot.memoryCompressed))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)

            Divider()
                .frame(height: 82)

            // Right: Quiet Bar-less Top Memory Processes
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("使用量の多いプロセス")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("現在値")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                if topProcesses.isEmpty {
                    Text("計測中…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                } else {
                    ForEach(topProcesses.prefix(4)) { proc in
                        HStack(spacing: 7) {
                            if let img = DashboardIconCache.shared.icon(forAppPath: proc.appPath) {
                                Image(nsImage: img)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "memorychip")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                            }
                            Text(proc.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text(formatMemorySize(proc.bytes))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    private func memoryLegendRow(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }

    private func formatGB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }

    private func formatMemorySize(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576
        return String(format: "%.0f MB", mb)
    }
}

private struct SemicircleMemoryArc: View {
    let appFraction: Double
    let wiredFraction: Double
    let compressedFraction: Double

    var body: some View {
        Canvas { ctx, size in
            let lineWidth: CGFloat = 8.5
            let radius = min(size.width / 2 - lineWidth, size.height - lineWidth)
            let center = CGPoint(x: size.width / 2, y: size.height - lineWidth / 2)

            func strokeArc(from startFrac: Double, to endFrac: Double, color: Color) {
                guard endFrac > startFrac + 0.004 else { return }
                let startDeg = 180.0 + 180.0 * min(1, max(0, startFrac))
                let endDeg = 180.0 + 180.0 * min(1, max(0, endFrac))
                var p = Path()
                p.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(startDeg),
                    endAngle: .degrees(endDeg),
                    clockwise: false
                )
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }

            // Track
            strokeArc(from: 0, to: 1, color: Color.primary.opacity(0.09))

            // Segments (with subtle gap)
            let aEnd = min(1.0, max(0, appFraction))
            let wStart = min(1.0, aEnd + 0.015)
            let wEnd = min(1.0, wStart + max(0, wiredFraction))
            let cStart = min(1.0, wEnd + 0.015)
            let cEnd = min(1.0, cStart + max(0, compressedFraction))

            strokeArc(from: 0, to: aEnd, color: TelemetryPalette.memApp)
            strokeArc(from: wStart, to: wEnd, color: TelemetryPalette.memWired)
            strokeArc(from: cStart, to: cEnd, color: TelemetryPalette.memComp.opacity(0.8))
        }
    }
}

// MARK: - 3. Battery Longevity Strip + Interactive 24h Powerlog Chart

struct BatteryLongevitySectionView: View {
    let battery: BatteryReading?
    let samples: [BatterySample]
    let screenOnHours: [ScreenOnHourBucket]
    let summary: BatterySummary
    let now: Date

    @State private var hoveredBucket: BatteryBucket?
    @State private var hoveredScreenHour: ScreenOnHourBucket?

    var body: some View {
        let alignedEnd = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let alignedStart = alignedEnd - 86_400

        VStack(alignment: .leading, spacing: 12) {
            // 4-Column Quiet Longevity & Drain Strip
            HStack(alignment: .top, spacing: 0) {
                longevityStat(
                    label: "推定残り時間",
                    value: remainingTimeText,
                    badge: nil,
                    badgeColor: .secondary,
                    detail: powerStateDetail
                )
                Divider().frame(height: 44).padding(.horizontal, 10)
                longevityStat(
                    label: "放置時の減少",
                    value: summary.sleepDrainPercent.map { "-\($0)%" } ?? "計測中",
                    badge: summary.sleepRatingLabel,
                    badgeColor: summary.sleepRatingLabel == "良好" ? .green : (summary.sleepRatingLabel == "標準" ? .blue : .orange),
                    detail: sleepDetailText
                )
                Divider().frame(height: 44).padding(.horizontal, 10)
                longevityStat(
                    label: "最大容量（健康度）",
                    value: battery?.healthPercent.map { String(format: "%.0f%%", $0) } ?? "—",
                    badge: battery?.cycleCount.map { "\($0)回" },
                    badgeColor: .secondary,
                    detail: capacityDetailText
                )
                Divider().frame(height: 44).padding(.horizontal, 10)
                longevityStat(
                    label: "バッテリー温度",
                    value: battery?.temperatureC.map { String(format: "%.1f°C", $0) } ?? "—",
                    badge: tempBadge.label,
                    badgeColor: tempBadge.color,
                    detail: tempDetailText
                )
            }
            .padding(.vertical, 2)

            Divider()

            // Interactive 24h Battery Bar Chart (Powerlog Backfilled, Hour-Aligned)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let hovered = hoveredBucket {
                        Text(hoveredDescription(hovered))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("バッテリー残量（過去24時間）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let lastText = lastChargedText {
                        Text(lastText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                InteractiveBatteryBarCanvas(
                    buckets: BatteryHistory.bucketsFilled(samples, now: now),
                    available: battery != nil,
                    startTs: alignedStart,
                    hoveredBucket: $hoveredBucket
                )

                HStack(spacing: 14) {
                    legendDot(color: .green, label: "使用中")
                    legendDot(color: .green.opacity(0.42), label: "スリープ（放置）")
                    legendDot(color: .cyan.opacity(0.55), label: "充電中")
                    Spacer()
                    if let lvl = battery?.level {
                        Text("現在 \(Int((lvl * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            // Aligned 24h Screen-On Usage Chart (Hourly Blue Bars, 0–60 min)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let sh = hoveredScreenHour {
                        Text(hoveredScreenDescription(sh))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("画面オンの使用状況")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let totalStr = totalScreenOnText(startTs: alignedStart, endTs: alignedEnd) {
                        Text(totalStr)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                InteractiveScreenOnBarCanvas(
                    hours: screenOnHours,
                    startTs: alignedStart,
                    hoveredHour: $hoveredScreenHour
                )
            }
        }
        .padding(.vertical, 4)
    }

    private func longevityStat(label: String, value: String, badge: String?, badgeColor: Color, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(badgeColor)
                        .lineLimit(1)
                }
            }
            Text(detail.isEmpty ? " " : detail)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var remainingTimeText: String {
        guard let b = battery else { return "電源接続" }
        if let mins = b.timeRemainingMinutes, mins > 0 {
            let h = mins / 60
            let m = mins % 60
            if b.charging {
                return h > 0 ? "満充電 \(h):\(String(format: "%02d", m))" : "満充電 \(m)分"
            }
            return h > 0 ? "約 \(h)時間\(m)分" : "約 \(m)分"
        }
        if b.charging { return "充電中" }
        if b.pluggedIn { return "電源接続" }
        return "計算中…"
    }

    private var powerStateDetail: String {
        guard let b = battery else { return "デスクトップ" }
        if let w = b.powerWatts {
            return b.charging ? String(format: "+%.1f W 給電", w) : String(format: "現在 %.1f W", w)
        }
        return b.pluggedIn ? "ACアダプタ" : "バッテリー駆動"
    }

    private var sleepDetailText: String {
        guard let hrs = summary.sleepDurationHours, let rate = summary.sleepDrainPerHour else {
            return "スリープ履歴なし"
        }
        return String(format: "%.0f時間 · %.2f%%/時", hrs, rate)
    }

    private var capacityDetailText: String {
        if let n = battery?.nominalCapacityMah, let d = battery?.designCapacityMah {
            return "\(n) / \(d) mAh"
        }
        return ""
    }

    private var tempBadge: (label: String?, color: Color) {
        guard let t = battery?.temperatureC else { return (nil, .secondary) }
        if t < 35.0 { return ("適正", .green) }
        if t < 40.0 { return ("やや温", .orange) }
        return ("高温", .red)
    }

    private var tempDetailText: String {
        if let avg = battery?.averageTemperatureC, let mx = battery?.maxTemperatureC {
            return String(format: "平均 %.1f° · 最大 %.0f°", avg, mx)
        }
        return ""
    }

    private var lastChargedText: String? {
        guard let date = summary.lastChargedDate, let pct = summary.lastChargedPercent else { return nil }
        let cal = Calendar.current
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        let timeStr = tf.string(from: date)

        let dayPrefix: String
        if cal.isDateInToday(date) {
            dayPrefix = "今日"
        } else if cal.isDateInYesterday(date) {
            dayPrefix = "昨日"
        } else {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
            if days == 2 {
                dayPrefix = "一昨日"
            } else {
                let df = DateFormatter()
                df.dateFormat = "M/d"
                dayPrefix = df.string(from: date)
            }
        }
        return "最終充電：\(dayPrefix) \(timeStr)（\(pct)%）"
    }

    private func hoveredDescription(_ bucket: BatteryBucket) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let stateStr = bucket.charging ? "充電中" : (bucket.isSleep ? "スリープ放置" : "使用中")
        return "\(df.string(from: bucket.start)) · 残量 \(Int((bucket.level * 100).rounded()))%（\(stateStr)）"
    }

    private func hoveredScreenDescription(_ hour: ScreenOnHourBucket) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let end = hour.hourStart.addingTimeInterval(3600)
        return "\(df.string(from: hour.hourStart))〜\(df.string(from: end)) · 画面オン \(Int(hour.minutes.rounded()))分"
    }

    private func totalScreenOnText(startTs: Double, endTs: Double) -> String? {
        let total = screenOnHours
            .filter { $0.hourStart.timeIntervalSince1970 >= startTs && $0.hourStart.timeIntervalSince1970 < endTs }
            .reduce(0.0) { $0 + $1.minutes }
        guard total >= 1 else { return nil }
        let mins = Int(total.rounded())
        let h = mins / 60
        let m = mins % 60
        if h > 0 && m > 0 { return "過去24時間合計：\(h)時間\(m)分" }
        if h > 0 { return "過去24時間合計：\(h)時間" }
        return "過去24時間合計：\(m)分"
    }
}

private struct InteractiveBatteryBarCanvas: View {
    let buckets: [BatteryBucket]
    let available: Bool
    let startTs: Double
    @Binding var hoveredBucket: BatteryBucket?

    var body: some View {
        GeometryReader { geo in
            let rightAxisW: CGFloat = 32
            let bottomAxisH: CGFloat = 16
            let plotW = max(1, geo.size.width - rightAxisW)
            let plotH = max(1, geo.size.height - bottomAxisH)

            let start = startTs

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let gridColor = Color.primary.opacity(0.08)
                    for idx in 0...4 {
                        let y = plotH * CGFloat(idx) / 4
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: plotW, y: y))
                        ctx.stroke(path, with: .color(gridColor), lineWidth: 0.5)
                    }
                    for idx in 0...8 {
                        let x = plotW * CGFloat(idx) / 8
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: plotH))
                        ctx.stroke(path, with: .color(gridColor), lineWidth: 0.5)
                    }

                    let barW = max(1.4, plotW / 96 - 1.1)
                    for bucket in buckets {
                        let fraction = (bucket.start.timeIntervalSince1970 - start) / 86_400
                        guard (0..<1).contains(fraction) else { continue }
                        let x = plotW * CGFloat(fraction)
                        let h = max(1.5, plotH * CGFloat(bucket.level))
                        let isHovered = (hoveredBucket?.start == bucket.start)

                        if bucket.charging {
                            let chargeBg = CGRect(x: x, y: 0, width: barW + 1.1, height: plotH)
                            ctx.fill(Path(chargeBg), with: .color(Color.cyan.opacity(0.11)))
                            let chargeStrip = CGRect(x: x, y: plotH + 2, width: barW + 1.1, height: 2)
                            ctx.fill(Path(chargeStrip), with: .color(Color.cyan.opacity(0.85)))
                        }

                        let barColor: Color = bucket.charging
                            ? Color.green
                            : (bucket.isSleep ? Color.green.opacity(isHovered ? 0.85 : 0.40) : Color.green.opacity(isHovered ? 1.0 : 0.92))

                        let barRect = CGRect(x: x, y: plotH - h, width: barW, height: h)
                        ctx.fill(Path(roundedRect: barRect, cornerRadius: 1.0), with: .color(barColor))
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        guard pt.x >= 0, pt.x <= plotW, pt.y >= 0, pt.y <= plotH else {
                            hoveredBucket = nil
                            return
                        }
                        let targetTs = start + Double(pt.x / plotW) * 86_400
                        hoveredBucket = buckets.min(by: {
                            abs($0.start.timeIntervalSince1970 - targetTs) < abs($1.start.timeIntervalSince1970 - targetTs)
                        })
                    case .ended:
                        hoveredBucket = nil
                    }
                }

                // Y-axis
                ForEach(Array(["100%", "50%", "0%"].enumerated()), id: \.offset) { idx, label in
                    Text(label)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: rightAxisW - 4, alignment: .trailing)
                        .position(x: plotW + rightAxisW / 2, y: CGFloat(idx) * plotH / 2)
                }

                // X-axis
                let formatter: DateFormatter = {
                    let df = DateFormatter()
                    df.dateFormat = "HH"
                    return df
                }()
                ForEach(0...4, id: \.self) { idx in
                    let dt = Date(timeIntervalSince1970: start + Double(idx) * 21_600)
                    Text(idx == 4 ? "現在" : formatter.string(from: dt))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .position(
                            x: min(max(12, plotW * CGFloat(idx) / 4), plotW - 12),
                            y: plotH + 11
                        )
                }

                if !available || buckets.isEmpty {
                    Text(available ? "バッテリー履歴を読み込み中…" : "バッテリーなし")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: plotW, height: plotH)
                }
            }
        }
        .frame(height: 86)
    }
}

private struct InteractiveScreenOnBarCanvas: View {
    let hours: [ScreenOnHourBucket]
    let startTs: Double
    @Binding var hoveredHour: ScreenOnHourBucket?

    var body: some View {
        GeometryReader { geo in
            let rightAxisW: CGFloat = 32
            let bottomAxisH: CGFloat = 16
            let plotW = max(1, geo.size.width - rightAxisW)
            let plotH = max(1, geo.size.height - bottomAxisH)

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let gridColor = Color.primary.opacity(0.08)
                    for idx in 0...2 {
                        let y = plotH * CGFloat(idx) / 2
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: plotW, y: y))
                        ctx.stroke(path, with: .color(gridColor), lineWidth: 0.5)
                    }
                    for idx in 0...8 {
                        let x = plotW * CGFloat(idx) / 8
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: plotH))
                        ctx.stroke(path, with: .color(gridColor), lineWidth: 0.5)
                    }

                    let slotW = plotW / 24.0
                    let gap: CGFloat = 3.0
                    for item in hours {
                        let fraction = (item.hourStart.timeIntervalSince1970 - startTs) / 86_400
                        guard (0..<1).contains(fraction), item.minutes >= 0.5 else { continue }
                        let x = plotW * CGFloat(fraction) + gap * 0.5
                        let w = max(2.5, slotW - gap)
                        let h = max(2.5, plotH * CGFloat(min(1.0, item.minutes / 60.0)))
                        let isHovered = (hoveredHour?.hourStart == item.hourStart)
                        let rect = CGRect(x: x, y: plotH - h, width: w, height: h)
                        ctx.fill(
                            Path(roundedRect: rect, cornerRadius: 2.5),
                            with: .color(Color.blue.opacity(isHovered ? 1.0 : 0.88))
                        )
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        guard pt.x >= 0, pt.x <= plotW, pt.y >= 0, pt.y <= plotH else {
                            hoveredHour = nil
                            return
                        }
                        let slotIdx = min(23, max(0, Int(floor((pt.x / plotW) * 24.0))))
                        let targetStart = startTs + Double(slotIdx) * 3600.0
                        hoveredHour = hours.first(where: { abs($0.hourStart.timeIntervalSince1970 - targetStart) < 1800 })
                            ?? ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: targetStart), minutes: 0)
                    case .ended:
                        hoveredHour = nil
                    }
                }

                // Y-axis
                ForEach(Array(["60分", "30分", "0分"].enumerated()), id: \.offset) { idx, label in
                    Text(label)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: rightAxisW - 4, alignment: .trailing)
                        .position(x: plotW + rightAxisW / 2, y: CGFloat(idx) * plotH / 2)
                }

                // X-axis (identical ticks to Battery chart above)
                let formatter: DateFormatter = {
                    let df = DateFormatter()
                    df.dateFormat = "HH"
                    return df
                }()
                ForEach(0...4, id: \.self) { idx in
                    let dt = Date(timeIntervalSince1970: startTs + Double(idx) * 21_600)
                    Text(idx == 4 ? "現在" : formatter.string(from: dt))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .position(
                            x: min(max(12, plotW * CGFloat(idx) / 4), plotW - 12),
                            y: plotH + 11
                        )
                }
            }
        }
        .frame(height: 68)
    }
}

// MARK: - 4. Per-App Energy Consumption Card (macOS Storage-Style Bar + Clean Top-N)

struct AppEnergyBreakdownCardView: View {
    let items: [AppEnergyItem]
    let totalJoules: Double
    @Binding var windowHours: Double
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("消費の割合")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if totalJoules > 0 {
                    Text(String(format: "· 合計 %.0f J", totalJoules))
                        .font(.system(size: 11).monospacedDigit())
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
                .frame(width: 126)
            }

            if items.isEmpty {
                Text("アプリ別エネルギー履歴を集計中です…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                // Smooth Continuous Proportional Bar
                let top4 = Array(items.prefix(4))
                let top4Sum = top4.reduce(0.0) { $0 + $1.sharePercent }
                let restPct = max(0, 100.0 - top4Sum)

                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        ForEach(Array(top4.enumerated()), id: \.element.id) { idx, item in
                            let frac = max(0.015, item.sharePercent / 100.0)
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

                // Clean Top-N App Rows
                let visible = showAll ? items : Array(items.prefix(4))
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { idx, item in
                        let accentColor = idx < TelemetryPalette.appSeries.count
                            ? TelemetryPalette.appSeries[idx]
                            : Color.secondary

                        HStack(spacing: 10) {
                            if let img = DashboardIconCache.shared.icon(forAppPath: item.appPath) {
                                Image(nsImage: img)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 20, height: 20)
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(accentColor.opacity(0.16))
                                    Text(String(item.displayName.prefix(1)))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(accentColor)
                                }
                                .frame(width: 20, height: 20)
                            }

                            HStack(spacing: 6) {
                                Text(item.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                if let tag = item.tag {
                                    Text(tag)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                            }

                            Spacer(minLength: 8)

                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.07))
                                    Capsule()
                                        .fill(accentColor)
                                        .frame(width: max(3, g.size.width * CGFloat(min(1, item.sharePercent / 100.0))))
                                }
                            }
                            .frame(width: 72, height: 5)

                            VStack(alignment: .trailing, spacing: 0) {
                                Text(String(format: "%.1f%%", item.sharePercent))
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Text(formatCPUDuration(item.cpuSeconds))
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 48, alignment: .trailing)
                        }
                        .padding(.vertical, 5)

                        if idx < visible.count - 1 {
                            Divider().opacity(0.45)
                        }
                    }
                }

                if items.count > 4 {
                    HStack {
                        Text("macOS Powerlog 実測（補助プロセス合算）")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button(showAll ? "上位4件に戻す" : "さらに表示（全\(items.count)件）") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAll.toggle()
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func formatCPUDuration(_ seconds: Double) -> String {
        if seconds >= 3600 {
            return String(format: "%.1f時間", seconds / 3600)
        } else if seconds >= 60 {
            return String(format: "%.0f分", seconds / 60)
        } else {
            return String(format: "%.0f秒", seconds)
        }
    }
}
