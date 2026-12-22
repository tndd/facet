import SwiftUI
import MonitorCore

/// Memory Card (Semicircle Pressure Arc + Quiet Top Memory Processes).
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
                        Text(TelemetryFormatting.gb(snapshot.memoryUsed))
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
                        Text("空き \(TelemetryFormatting.gb(freeBytes))")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    memoryLegendRow(color: TelemetryPalette.memApp, label: "アプリ", value: TelemetryFormatting.gb(snapshot.memoryApp))
                    memoryLegendRow(color: TelemetryPalette.memWired, label: "確保", value: TelemetryFormatting.gb(snapshot.memoryWired))
                    memoryLegendRow(color: TelemetryPalette.memComp.opacity(0.8), label: "圧縮", value: TelemetryFormatting.gb(snapshot.memoryCompressed))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)

            Divider()
                .frame(height: 82)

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
                            Text(TelemetryFormatting.memorySize(proc.bytes))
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

            strokeArc(from: 0, to: 1, color: Color.primary.opacity(0.09))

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
