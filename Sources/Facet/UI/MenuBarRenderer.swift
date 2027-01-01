import AppKit
import MonitorCore

extension NSColor {
    static let facetCpuTint = NSColor.systemBlue
    static let facetGpuTint = NSColor.systemPurple
    static let facetMemoryTint = NSColor.systemOrange
    static let facetAntiSleepActive = NSColor(calibratedRed: 0.14, green: 0.80, blue: 0.42, alpha: 1.0)
}

private let cachedParagraphStyles: [NSTextAlignment: NSParagraphStyle] = {
    var map: [NSTextAlignment: NSParagraphStyle] = [:]
    for align in [NSTextAlignment.left, .center, .right, .natural] {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        map[align] = p.copy() as? NSParagraphStyle ?? p
    }
    return map
}()

func facetDrawText(
    _ value: String,
    _ rect: NSRect,
    size: CGFloat = 11,
    color: NSColor = .labelColor,
    weight: NSFont.Weight = .regular,
    align: NSTextAlignment = .left,
    mono: Bool = false
) {
    let paragraph = cachedParagraphStyles[align] ?? {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        return p
    }()
    let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    (value as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
}

/// Renders:
/// - Single Icon Mode: Framed mini console with 3 uneven meter bars (M-2, matching D-2 AppIcon)
///   (monochrome template when idle, emerald green when Anti-Sleep is ON)
/// - Expanded Mode: Metrics readout ONLY (NO app icon! Translucent green background when Anti-Sleep is ON)
enum MenuBarRenderer {
    static let iconSize = NSSize(width: 20, height: 18)
    static let pairWidth: CGFloat = 38
    static let metricsInset: CGFloat = 4
    static let metricsSize = NSSize(width: pairWidth * 3 + 2 * metricsInset, height: 22)

    struct ExpandedRenderKey: Equatable {
        let cpuPercent: Int?
        let gpuPercent: Int?
        let memPercent: Int?
        let antiSleepActive: Bool
        let isDarkMenuBar: Bool
    }

    private static let cachedTemplateIcon: NSImage = renderConsoleIcon(antiSleepActive: false)
    private static let cachedActiveIcon: NSImage = renderConsoleIcon(antiSleepActive: true)

    static func consoleIcon(antiSleepActive: Bool) -> NSImage {
        antiSleepActive ? cachedActiveIcon : cachedTemplateIcon
    }

    private static func renderConsoleIcon(antiSleepActive: Bool) -> NSImage {
        let image = NSImage(size: iconSize, flipped: true) { _ in
            let fg: NSColor = antiSleepActive ? .facetAntiSleepActive : .black

            // Outer rounded console bezel (M-2)
            let framePath = NSBezierPath(
                roundedRect: NSRect(x: 1.5, y: 2.0, width: 17.0, height: 14.0),
                xRadius: 3.4,
                yRadius: 3.4
            )
            framePath.lineWidth = 1.35
            fg.setStroke()
            framePath.stroke()

            // 3 uneven horizontal meter bars (CPU / GPU / Memory) with subtle guide tracks
            let bars: [(y: CGFloat, activeW: CGFloat)] = [
                (5.0,  7.2),
                (8.15, 4.6),
                (11.3, 9.8)
            ]
            let trackX: CGFloat = 4.2
            let trackW: CGFloat = 11.6
            let barH: CGFloat = 1.7
            let barR: CGFloat = barH / 2.0

            for bar in bars {
                fg.withAlphaComponent(0.26).setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: trackX, y: bar.y, width: trackW, height: barH),
                    xRadius: barR,
                    yRadius: barR
                ).fill()

                fg.setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: trackX, y: bar.y, width: bar.activeW, height: barH),
                    xRadius: barR,
                    yRadius: barR
                ).fill()
            }
            return true
        }
        image.isTemplate = !antiSleepActive
        image.accessibilityDescription = antiSleepActive ? "Facet（スリープ防止ON）" : "Facet"
        return image
    }

    static func percentages(_ snapshot: Snapshot) -> [Double?] {
        [
            snapshot.cpu,
            snapshot.gpu,
            snapshot.memoryTotal > 0 ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) : nil
        ]
    }

    /// Round displayed percentages to 5% steps so minor jitter never forces menu bar redraws.
    private static func roundedPercentStep(_ value: Double) -> Int {
        min(100, max(0, Int((value * 20.0).rounded()) * 5))
    }

    static func expandedRenderKey(snapshot: Snapshot, antiSleepActive: Bool, isDarkMenuBar: Bool) -> ExpandedRenderKey {
        let vals = percentages(snapshot)
        return ExpandedRenderKey(
            cpuPercent: vals[0].map(roundedPercentStep),
            gpuPercent: vals[1].map(roundedPercentStep),
            memPercent: vals[2].map(roundedPercentStep),
            antiSleepActive: antiSleepActive,
            isDarkMenuBar: isDarkMenuBar
        )
    }

    static func expandedImage(snapshot: Snapshot, antiSleepActive: Bool, isDarkMenuBar: Bool) -> NSImage {
        let values = percentages(snapshot)
        let image = NSImage(size: metricsSize, flipped: false) { _ in
            // Follow the status button's effective appearance (macOS automatically reports dark
            // over dark wallpapers even in Light Mode, and light over light wallpapers / Reduce Transparency).
            let baseForeground: NSColor = isDarkMenuBar ? .white : .black
            let labelColor = baseForeground.withAlphaComponent(isDarkMenuBar ? 0.75 : 0.65)
            if antiSleepActive {
                let tint = isDarkMenuBar ? NSColor.facetAntiSleepActive
                    : NSColor(srgbRed: 0, green: 0.52, blue: 0.22, alpha: 1)
                tint.withAlphaComponent(isDarkMenuBar ? 0.27 : 0.18).setFill()
                NSBezierPath(roundedRect: NSRect(origin: .zero, size: metricsSize), xRadius: 6, yRadius: 6).fill()
            }

            for (index, entry) in zip(["CPU", "GPU", "RAM"], values).enumerated() {
                let x = metricsInset + CGFloat(index) * pairWidth
                let track = NSRect(x: x + 1, y: 3, width: 3, height: 16)
                baseForeground.withAlphaComponent(isDarkMenuBar ? 0.18 : 0.14).setFill()
                NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
                if let rawVal = entry.1 {
                    let stepped = Double(roundedPercentStep(rawVal)) / 100.0
                    if stepped > 0 {
                        [NSColor.facetCpuTint, .facetGpuTint, .facetMemoryTint][index].setFill()
                        NSBezierPath(
                            roundedRect: NSRect(
                                x: track.minX,
                                y: track.minY,
                                width: track.width,
                                height: max(1, track.height * min(1, max(0, stepped)))
                            ),
                            xRadius: 1.5, yRadius: 1.5
                        ).fill()
                    }
                }
                facetDrawText(entry.0, NSRect(x: x + 8, y: 13, width: 30, height: 9),
                              size: 6.5, color: labelColor, weight: .medium)
                facetDrawText(entry.1.map { "\(roundedPercentStep($0))%" } ?? "—",
                              NSRect(x: x + 8, y: 0, width: 30, height: 14),
                              size: 10, color: baseForeground, weight: .medium, align: .right, mono: true)
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = antiSleepActive ? "Facet 状態表示（スリープ防止ON）" : "Facet 状態表示"
        return image
    }
}
