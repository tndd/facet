import AppKit
import MonitorCore

extension NSColor {
    static let facetCpuTint = NSColor.systemBlue
    static let facetGpuTint = NSColor.systemPurple
    static let facetMemoryTint = NSColor.systemOrange
    static let facetAntiSleepActive = NSColor(calibratedRed: 0.14, green: 0.80, blue: 0.42, alpha: 1.0)
}

func facetDrawText(
    _ value: String,
    _ rect: NSRect,
    size: CGFloat = 11,
    color: NSColor = .labelColor,
    weight: NSFont.Weight = .regular,
    align: NSTextAlignment = .left,
    mono: Bool = false
) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = align
    paragraph.lineBreakMode = .byTruncatingTail
    let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    (value as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
}

/// Renders:
/// - Single Icon Mode: Isometric 4-rhombus (ひし形) glyph matching the Lv.2 AppIcon silhouette
///   (monochrome template when idle, emerald green when Anti-Sleep is ON)
/// - Expanded Mode: Metrics readout ONLY (NO app icon! Text tints emerald green when Anti-Sleep is ON)
enum MenuBarRenderer {
    // Slightly wider horizontal aspect ratio (22x18) so the 4 isometric diamonds read clearly as rhombuses, not squares
    static let iconSize = NSSize(width: 22, height: 18)
    static let pairWidth: CGFloat = 38
    static let metricsSize = NSSize(width: pairWidth * 3, height: 22)

    static func diamondIcon(antiSleepActive: Bool, darkMenuBar: Bool, forTemplate: Bool = true) -> NSImage {
        let image = NSImage(size: iconSize, flipped: false) { rect in
            let cx = rect.midX
            let cy = rect.midY
            // Isometric wide rhombus proportions (~1.42 : 1) matching Lv.2 AppIcon tiles!
            let rx: CGFloat = 4.15
            let ry: CGFloat = 2.80
            let ox: CGFloat = 4.95
            let oy: CGFloat = 3.45

            let centers: [(CGFloat, CGFloat)] = [
                (cx, cy + oy),      // Top rhombus
                (cx - ox, cy),      // Left rhombus
                (cx + ox, cy),      // Right rhombus
                (cx, cy - oy)       // Bottom rhombus
            ]

            let fillColor: NSColor
            if antiSleepActive {
                fillColor = .facetAntiSleepActive
            } else if forTemplate {
                fillColor = .black
            } else {
                fillColor = darkMenuBar ? .white : .black
            }

            fillColor.setFill()
            for (dx, dy) in centers {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: dx, y: dy + ry))
                path.line(to: NSPoint(x: dx + rx, y: dy))
                path.line(to: NSPoint(x: dx, y: dy - ry))
                path.line(to: NSPoint(x: dx - rx, y: dy))
                path.close()
                path.fill()
            }
            return true
        }
        image.isTemplate = (!antiSleepActive && forTemplate)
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

    static func expandedImage(snapshot: Snapshot, antiSleepActive: Bool, dark: Bool) -> NSImage {
        let values = percentages(snapshot)
        let image = NSImage(size: metricsSize, flipped: false) { _ in
            // Always render crisp white foreground (matching Dark Mode) in Expanded Mode so it stays legible over dark wallpapers in Light Mode too
            let baseForeground: NSColor = .white
            let textColor: NSColor = antiSleepActive ? .facetAntiSleepActive : baseForeground
            let labelColor: NSColor = antiSleepActive
                ? NSColor.facetAntiSleepActive.withAlphaComponent(0.92)
                : baseForeground.withAlphaComponent(0.75)

            for (index, entry) in zip(["CPU", "GPU", "RAM"], values).enumerated() {
                let x = CGFloat(index) * pairWidth
                let track = NSRect(x: x + 1, y: 3, width: 3, height: 16)
                baseForeground.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
                if let value = entry.1, value > 0 {
                    [NSColor.facetCpuTint, .facetGpuTint, .facetMemoryTint][index].setFill()
                    NSBezierPath(
                        roundedRect: NSRect(
                            x: track.minX,
                            y: track.minY,
                            width: track.width,
                            height: max(1, track.height * min(1, max(0, value)))
                        ),
                        xRadius: 1.5, yRadius: 1.5
                    ).fill()
                }
                facetDrawText(entry.0, NSRect(x: x + 8, y: 13, width: 30, height: 9),
                              size: 6.5, color: labelColor, weight: .medium)
                facetDrawText(entry.1.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                              NSRect(x: x + 8, y: 0, width: 30, height: 14),
                              size: 10, color: textColor, weight: .medium, align: .right, mono: true)
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = antiSleepActive ? "Facet 状態表示（スリープ防止ON）" : "Facet 状態表示"
        return image
    }
}
