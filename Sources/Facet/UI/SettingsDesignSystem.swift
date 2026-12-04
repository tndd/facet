import SwiftUI
import AppKit
import FacetCore
import MonitorCore

// MARK: - Sidebar Squircle Badge (macOS System Settings style)

struct SidebarIconBadge: View {
    let symbol: String
    let topColor: Color
    let bottomColor: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topColor, bottomColor],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                )
                .shadow(color: bottomColor.opacity(0.22), radius: 1.5, x: 0, y: 1)

            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - App Icon View (Twilight Prism)

struct FacetAppIconView: View {
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let img = NSApp.applicationIconImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.indigo, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.16), radius: size * 0.12, x: 0, y: size * 0.05)
    }
}

// MARK: - Tactile Apple Keycap Pill

struct KeycapView: View {
    let label: String
    var isCapturing: Bool = false
    var isEmphasized: Bool = false
    var minWidth: CGFloat = 40

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let topFill = isCapturing
            ? Color.orange.opacity(isDark ? 0.30 : 0.16)
            : (isEmphasized
                ? Color.accentColor.opacity(isDark ? 0.28 : 0.14)
                : (isDark ? Color.white.opacity(0.13) : Color.white))
        let bottomFill = isCapturing
            ? Color.orange.opacity(isDark ? 0.18 : 0.08)
            : (isEmphasized
                ? Color.accentColor.opacity(isDark ? 0.16 : 0.06)
                : (isDark ? Color.white.opacity(0.07) : Color(nsColor: .controlBackgroundColor)))
        let borderColor = isCapturing
            ? Color.orange
            : (isEmphasized
                ? Color.accentColor.opacity(0.55)
                : (isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.15)))

        Text(label)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(isCapturing ? .orange : (isEmphasized ? Color.accentColor : .primary))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(minWidth: minWidth, minHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [topFill, bottomFill],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isCapturing ? 1.5 : 0.75)
            )
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.10), radius: 0.5, x: 0, y: 1)
    }
}

// MARK: - Action Icon Badge (App Icon or Tinted SF Symbol)

struct ActionIconBadge: View {
    let action: CuratedAction
    var size: CGFloat = 20

    var body: some View {
        if case .launchApp(let path, _) = action,
           FileManager.default.fileExists(atPath: path) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            let meta = symbolMeta(for: action)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(meta.tint.opacity(0.14))
                Image(systemName: meta.symbol)
                    .font(.system(size: size * 0.56, weight: .semibold))
                    .foregroundStyle(meta.tint)
            }
            .frame(width: size, height: size)
        }
    }

    private func symbolMeta(for action: CuratedAction) -> (symbol: String, tint: Color) {
        switch action {
        case .launchApp:              return ("app.dashed", .blue)
        case .toggleAppearance:       return ("circle.lefthalf.filled", .indigo)
        case .keyboardBacklightDown:  return ("light.min", .orange)
        case .keyboardBacklightUp:    return ("light.max", .orange)
        case .startScreenSaver:       return ("sparkles.tv", .purple)
        case .lockScreen:             return ("lock.fill", .red)
        case .switchSpaceLeft:        return ("arrow.left.square", .teal)
        case .switchSpaceRight:       return ("arrow.right.square", .teal)
        case .displayBrightnessDown:  return ("sun.min", .yellow)
        case .displayBrightnessUp:    return ("sun.max.fill", .yellow)
        case .volumeDown:             return ("speaker.wave.1.fill", .pink)
        case .volumeUp:               return ("speaker.wave.3.fill", .pink)
        case .volumeMute:             return ("speaker.slash.fill", .secondary)
        case .eisu:                   return ("character", .blue)
        case .kana:                   return ("character.ja", .blue)
        case .toggleAntiSleep:        return ("bolt.shield.fill", .green)
        }
    }
}

// MARK: - Circular Ring Metric Gauge (Dashboard)

struct RingMetricView: View {
    let title: String
    let fraction: Double?
    let valueText: String
    var detailText: String = ""
    let tint: Color
    var secondaryTint: Color? = nil

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 5.5)

                Circle()
                    .trim(from: 0, to: CGFloat(min(1, max(0, fraction ?? 0))))
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [tint, secondaryTint ?? tint.opacity(0.72), tint]),
                            center: .center,
                            startAngle: .degrees(-90),
                            endAngle: .degrees(270)
                        ),
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.55, dampingFraction: 0.85), value: fraction ?? 0)

                Text(valueText)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: valueText)
            }
            .frame(width: 66, height: 66)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                Text(detailText.isEmpty ? " " : detailText)
                    .font(.system(size: 10, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

// MARK: - Native SwiftUI 24h Battery History Chart

struct BatteryHistoryChartSwiftUI: View {
    let samples: [BatterySample]
    let available: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("バッテリー履歴（過去24時間）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if available, let latest = samples.last {
                    HStack(spacing: 4) {
                        Image(systemName: latest.charging ? "bolt.fill" : "battery.100")
                            .font(.system(size: 10))
                            .foregroundStyle(latest.charging ? .green : .secondary)
                        Text(String(format: "%.0f%%", latest.level * 100))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            GeometryReader { geo in
                let rightAxisW: CGFloat = 28
                let bottomAxisH: CGFloat = 16
                let plotW = max(1, geo.size.width - rightAxisW)
                let plotH = max(1, geo.size.height - bottomAxisH)

                let end = ceil(now.timeIntervalSince1970 / 900) * 900
                let start = end - 86_400
                let buckets = BatteryHistory.buckets(samples, now: now)

                ZStack(alignment: .topLeading) {
                    // Grid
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

                        // Bars
                        let barW = max(1.2, plotW / 96 - 1.1)
                        for bucket in buckets {
                            let fraction = (bucket.start.timeIntervalSince1970 - start) / 86_400
                            guard (0..<1).contains(fraction) else { continue }
                            let x = plotW * CGFloat(fraction)
                            let h = max(1.5, plotH * CGFloat(bucket.level))

                            if bucket.charging {
                                let chargeBg = CGRect(x: x, y: 0, width: barW + 1.1, height: plotH)
                                ctx.fill(Path(chargeBg), with: .color(Color.green.opacity(0.10)))
                                let chargeStrip = CGRect(x: x, y: plotH + 2, width: barW + 1.1, height: 2)
                                ctx.fill(Path(chargeStrip), with: .color(Color.green.opacity(0.85)))
                            }

                            let barRect = CGRect(x: x, y: plotH - h, width: barW, height: h)
                            let rounded = Path(roundedRect: barRect, cornerRadius: 1.0)
                            ctx.fill(rounded, with: .color(Color.green.opacity(0.92)))
                        }
                    }

                    // Y-axis labels
                    ForEach(Array(["100", "50", "0"].enumerated()), id: \.offset) { idx, label in
                        Text(label)
                            .font(.system(size: 8.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: rightAxisW - 4, alignment: .trailing)
                            .position(x: plotW + rightAxisW / 2, y: CGFloat(idx) * plotH / 2)
                    }

                    // X-axis hour labels
                    let formatter: DateFormatter = {
                        let df = DateFormatter()
                        df.dateFormat = "HH"
                        return df
                    }()
                    ForEach(0...4, id: \.self) { idx in
                        let dt = Date(timeIntervalSince1970: start + Double(idx) * 21_600)
                        Text(formatter.string(from: dt))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .position(
                                x: min(max(10, plotW * CGFloat(idx) / 4), plotW - 10),
                                y: plotH + 11
                            )
                    }

                    if !available || samples.count < 3 {
                        Text(available ? "履歴を記録しています…" : "バッテリーなし")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: plotW, height: plotH)
                    }
                }
            }
            .frame(height: 92)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 3 Miniature Menu Bar Preview Cards (System Settings Appearance style)

struct MenuBarModePreviewCard: View {
    let mode: MenuBarMode
    let isSelected: Bool
    let antiSleepActive: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var title: String {
        switch mode {
        case .hidden: return "非表示"
        case .singleIcon: return "アイコン"
        case .expanded: return "状態表示"
        }
    }

    private var subtitle: String {
        switch mode {
        case .hidden: return "Alfred から開く"
        case .singleIcon: return "ひし形シンボル"
        case .expanded: return "CPU・GPU・RAM"
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        Button(action: onSelect) {
            VStack(spacing: 8) {
                // Miniature macOS Desktop + Menu Bar
                ZStack(alignment: .top) {
                    // Subtle wallpaper backdrop
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: isDark
                                    ? [Color(red: 0.14, green: 0.17, blue: 0.27), Color(red: 0.10, green: 0.11, blue: 0.17)]
                                    : [Color(red: 0.78, green: 0.85, blue: 0.96), Color(red: 0.88, green: 0.84, blue: 0.96)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    // Translucent top menu bar strip
                    VStack(spacing: 0) {
                        HStack(spacing: 5) {
                            Spacer(minLength: 4)
                            modeGlyph
                            // Mock system icons (Wi-Fi + Battery)
                            Image(systemName: "wifi")
                                .font(.system(size: 7, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.65))
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.secondary.opacity(0.55))
                                .frame(width: 11, height: 5.5)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(.ultraThinMaterial)

                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)

                        Spacer()

                        // Subtle hint inside desktop area for Hidden mode
                        if mode == .hidden {
                            HStack(spacing: 3) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 8, weight: .medium))
                                Text("Facet")
                                    .font(.system(size: 8.5, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .padding(.bottom, 9)
                        }
                    }
                }
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                            lineWidth: isSelected ? 2.2 : 0.75
                        )
                )
                .shadow(color: isSelected ? Color.accentColor.opacity(0.18) : .clear, radius: 4, y: 1)

                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var modeGlyph: some View {
        let activeColor: Color = antiSleepActive ? Color(red: 0.14, green: 0.80, blue: 0.42) : .primary
        switch mode {
        case .hidden:
            EmptyView()
        case .singleIcon:
            FacetFourDiamondShape()
                .fill(activeColor)
                .frame(width: 13, height: 10)
        case .expanded:
            HStack(spacing: 3) {
                miniBar(height: 7, color: .blue)
                miniBar(height: 4.5, color: .purple)
                miniBar(height: 8.5, color: .orange)
                Text("24%")
                    .font(.system(size: 7.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(activeColor)
            }
        }
    }

    private func miniBar(height: CGFloat, color: Color) -> some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(Color.primary.opacity(0.15)).frame(width: 2.2, height: 10)
            Capsule().fill(color).frame(width: 2.2, height: height)
        }
    }
}

/// Vector silhouette of the 4 isometric rhombuses matching MenuBarRenderer.diamondIcon
struct FacetFourDiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.19
        let ry = rect.height * 0.16
        let ox = rect.width * 0.225
        let oy = rect.height * 0.195

        let centers: [(CGFloat, CGFloat)] = [
            (cx, cy - oy),
            (cx - ox, cy),
            (cx + ox, cy),
            (cx, cy + oy)
        ]

        for (dx, dy) in centers {
            path.move(to: CGPoint(x: dx, y: dy - ry))
            path.addLine(to: CGPoint(x: dx + rx, y: dy))
            path.addLine(to: CGPoint(x: dx, y: dy + ry))
            path.addLine(to: CGPoint(x: dx - rx, y: dy))
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Window Hover Move & Resize Visual Cards

struct WindowGestureVisualCard: View {
    enum Mode { case move, resize }

    let mode: Mode
    @Binding var enabled: Bool
    @Binding var modifier: ModifierKey

    @Environment(\.colorScheme) private var colorScheme

    private var title: String {
        mode == .move ? "ホバー移動" : "ホバー拡大縮小"
    }

    private var caption: String {
        mode == .move ? "カーソル下のウィンドウを移動" : "近い端・角を基準にリサイズ"
    }

    private var modifierGlyph: String {
        switch modifier {
        case .control: return "⌃"
        case .option:  return "⌥"
        case .command: return "⌘"
        case .shift:   return "⇧"
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            previewCanvas(isDark: isDark)
            headerRow
            modifierRow
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .frame(maxWidth: .infinity)
    }

    private func previewCanvas(isDark: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))

            miniatureWindow(isDark: isDark)

            KeycapView(label: modifierGlyph, isEmphasized: enabled, minWidth: 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(8)
        }
        .frame(height: 84)
        .opacity(enabled ? 1.0 : 0.65)
    }

    private func miniatureWindow(isDark: Bool) -> some View {
        let dotAlpha = enabled ? 0.85 : 0.35
        let barFill = isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
        let strokeColor = enabled ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12)
        let strokeWidth: CGFloat = enabled ? 1.2 : 0.75

        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Circle().fill(Color.red.opacity(dotAlpha)).frame(width: 5, height: 5)
                Circle().fill(Color.yellow.opacity(dotAlpha)).frame(width: 5, height: 5)
                Circle().fill(Color.green.opacity(dotAlpha)).frame(width: 5, height: 5)
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(height: 13)
            .background(barFill)

            windowCenterGlyph
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 96, height: 60)
        .background(isDark ? Color(white: 0.17) : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: strokeWidth)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.08), radius: 4, y: 2)
    }

    @ViewBuilder
    private var windowCenterGlyph: some View {
        ZStack {
            if mode == .resize {
                VStack(spacing: 0) {
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                }
                HStack(spacing: 0) {
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(enabled ? Color.accentColor : .secondary)
            } else {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(enabled ? Color.accentColor : .secondary)
            }
        }
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(caption)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var modifierRow: some View {
        HStack {
            Text("修飾キー")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Picker("", selection: $modifier) {
                ForEach(ModifierKey.allCases, id: \.self) { m in
                    Text(m.shortSymbolLabel).tag(m)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 116)
            .disabled(!enabled)
        }
    }
}

extension ModifierKey {
    var shortSymbolLabel: String {
        switch self {
        case .control: return "⌃ Control"
        case .option:  return "⌥ Option"
        case .command: return "⌘ Command"
        case .shift:   return "⇧ Shift"
        }
    }
}

// MARK: - Live Glass Trackpad Visual (3-Finger Force Touch)

struct LiveTrackpadPadView: View {
    let fingers: Int
    let stage: Int
    let pressure: Double
    let requiredStage: Int
    let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let isForceActive = stage >= requiredStage && fingers >= 3

        HStack(spacing: 16) {
            // Miniature Force Touch Trackpad
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(white: 0.21), Color(white: 0.16)]
                                : [Color(white: 0.94), Color(white: 0.89)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isForceActive
                                    ? Color.accentColor
                                    : (isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.14)),
                                lineWidth: isForceActive ? 1.8 : 0.75
                            )
                    )
                    .shadow(color: isForceActive ? Color.accentColor.opacity(0.28) : .clear, radius: 6)

                // Touch points (live fingers if touching, subtle 3-dot hint when idle)
                HStack(spacing: 14) {
                    let displayCount = fingers > 0 ? min(fingers, 4) : 3
                    let isLive = fingers > 0
                    ForEach(0..<displayCount, id: \.self) { idx in
                        let yOffset: CGFloat = (displayCount == 3 && idx == 1) ? -5 : 0
                        Circle()
                            .fill(
                                isLive
                                    ? (stage >= 2 ? Color.accentColor : Color.accentColor.opacity(0.65))
                                    : Color.primary.opacity(0.14)
                            )
                            .frame(
                                width: isLive ? (stage >= 2 ? 17 : 13) : 11,
                                height: isLive ? (stage >= 2 ? 17 : 13) : 11
                            )
                            .overlay(
                                Circle()
                                    .stroke(Color.accentColor.opacity(isLive && stage >= 1 ? 0.5 : 0), lineWidth: 3)
                                    .scaleEffect(stage >= 2 ? 1.35 : 1.15)
                            )
                            .offset(y: yOffset)
                            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: fingers)
                            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: stage)
                    }
                }
            }
            .frame(width: 118, height: 74)
            .opacity(enabled ? 1.0 : 0.45)

            // Live 2-stage pressure feedback readout
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(fingers > 0 ? "\(fingers)本指を検出中" : "トラックパッドで試せます")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(fingers > 0 ? .primary : .secondary)
                    Spacer()
                    if stage > 0 {
                        Text(stage >= 2 ? "フォースタッチ" : "クリック")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(stage >= 2 ? .white : Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(stage >= 2 ? Color.accentColor : Color.accentColor.opacity(0.14))
                            )
                    }
                }

                // 2-Segment Pressure Meter
                HStack(spacing: 4) {
                    stageSegment(
                        label: "1段目 クリック",
                        fillFraction: stage >= 2 ? 1.0 : (stage == 1 ? max(0.35, pressure) : 0.0),
                        isTarget: requiredStage == 1
                    )
                    stageSegment(
                        label: "2段目 強く押す",
                        fillFraction: stage >= 2 ? max(0.45, pressure) : 0.0,
                        isTarget: requiredStage == 2
                    )
                }
            }
            .opacity(enabled ? 1.0 : 0.5)
        }
        .padding(.vertical, 4)
    }

    private func stageSegment(label: String, fillFraction: Double, isTarget: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(isTarget ? Color.accentColor : Color.accentColor.opacity(0.65))
                        .frame(width: geo.size.width * CGFloat(min(1, max(0, fillFraction))))
                        .animation(.easeOut(duration: 0.12), value: fillFraction)
                }
            }
            .frame(height: 6)

            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(isTarget ? .secondary : .tertiary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Visual Command Eikana Keycap Pair

struct EikanaKeycapVisual: View {
    let swapLeftRight: Bool
    let enabled: Bool

    var body: some View {
        HStack(spacing: 12) {
            eikanaChip(
                side: "左",
                result: swapLeftRight ? "かな" : "英数",
                tint: swapLeftRight ? .purple : .blue
            )
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            eikanaChip(
                side: "右",
                result: swapLeftRight ? "英数" : "かな",
                tint: swapLeftRight ? .blue : .purple
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .opacity(enabled ? 1.0 : 0.45)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: swapLeftRight)
    }

    private func eikanaChip(side: String, result: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            KeycapView(label: "\(side) ⌘", isEmphasized: enabled, minWidth: 48)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(result)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(enabled ? tint : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(tint.opacity(enabled ? 0.12 : 0.05), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Subtle Inline Alert Banner (Grouped Form compatible)

struct InlineAlertCard: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.15))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}
