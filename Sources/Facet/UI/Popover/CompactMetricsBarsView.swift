import AppKit

/// Compact horizontal bar meters (NO dots) matching Facet's Natural Hardware palette.
/// Clicking anywhere opens the Performance tab.
final class CompactMetricsBarsView: FlippedNSView {
    struct RowData: Equatable {
        let label: String
        let valueText: String
        let fraction: Double
        let tint: NSColor

        static func == (lhs: RowData, rhs: RowData) -> Bool {
            lhs.label == rhs.label
                && lhs.valueText == rhs.valueText
                && abs(lhs.fraction - rhs.fraction) < 0.005
                && lhs.tint == rhs.tint
        }
    }

    var rows: [RowData] = [] {
        didSet {
            if rows != oldValue { needsDisplay = true }
        }
    }

    /// Pass clicks straight through to the parent clickable CardSurfaceView.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let padX: CGFloat = 11
        let topPad: CGFloat = 9
        let rowHeight: CGFloat = 25
        let barHeight: CGFloat = 5
        let contentW = bounds.width - padX * 2

        for (i, row) in rows.enumerated() {
            let y = topPad + CGFloat(i) * rowHeight

            // Leading color dot
            let dotRect = NSRect(x: padX, y: y + 3.5, width: 5.5, height: 5.5)
            row.tint.setFill()
            NSBezierPath(ovalIn: dotRect).fill()

            // Label
            facetDrawText(
                row.label,
                NSRect(x: padX + 10, y: y, width: 88, height: 13),
                size: 10.5,
                color: .labelColor,
                weight: .medium
            )

            // Value right-aligned
            facetDrawText(
                row.valueText,
                NSRect(x: padX + 80, y: y, width: contentW - 80, height: 13),
                size: 10.5,
                color: .secondaryLabelColor,
                weight: .semibold,
                align: .right,
                mono: true
            )

            // Clean horizontal bar (NO dots)
            let barY = y + 15.5
            let trackRect = NSRect(x: padX, y: barY, width: contentW, height: barHeight)
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: barHeight / 2, yRadius: barHeight / 2).fill()

            let clamped = min(1.0, max(0.0, row.fraction))
            if clamped > 0 {
                let fillW = max(barHeight, contentW * CGFloat(clamped))
                let fillRect = NSRect(x: padX, y: barY, width: fillW, height: barHeight)
                row.tint.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: barHeight / 2, yRadius: barHeight / 2).fill()
            }
        }
    }
}
