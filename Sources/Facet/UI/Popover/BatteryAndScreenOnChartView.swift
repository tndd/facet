import AppKit
import MonitorCore

/// Unified Battery card inside the click popover:
/// Header + inline (Remaining Time | Drain Slope with same-line rating dot) + 24h Battery bars + 24h Screen-On bars.
final class BatteryAndScreenOnChartView: FlippedNSView {
    struct QuickSummary: Equatable {
        let leftTitle: String
        let leftValue: String
        let rightTitle: String
        let rightValue: String
        let rightBadge: String
        let rightTint: NSColor
    }

    var filledBuckets: [BatteryBucket] = [] {
        didSet { if filledBuckets != oldValue { needsDisplay = true } }
    }
    var screenOnHours: [ScreenOnHourBucket] = [] {
        didSet { if screenOnHours != oldValue { needsDisplay = true } }
    }
    var quickSummary: QuickSummary? {
        didSet { if quickSummary != oldValue { needsDisplay = true } }
    }
    var available = true {
        didSet { if available != oldValue { needsDisplay = true } }
    }
    var now = Date() {
        didSet {
            let newHour = Int(ceil(now.timeIntervalSince1970 / 3600))
            let oldHour = Int(ceil(oldValue.timeIntervalSince1970 / 3600))
            if newHour != oldHour { needsDisplay = true }
        }
    }

    /// Pass clicks straight through to the parent clickable CardSurfaceView.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let padLeft: CGFloat = 10
        let rightAxisW: CGFloat = 28
        let plotW = bounds.width - padLeft - rightAxisW

        // 24h window aligned to the hour.
        let end = ceil(now.timeIntervalSince1970 / 3600) * 3600
        let start = end - 86_400

        // --- TOP: INTEGRATED QUICK SUMMARY STRIP (Remaining Time | Drain Slope, exact 2-line height) ---
        let summaryTop: CGFloat = 9
        if let q = quickSummary {
            let divX: CGFloat = 122
            let leftW: CGFloat = divX - padLeft - 8
            let rightX: CGFloat = divX + 10
            let rightW: CGFloat = bounds.width - rightX - padLeft

            // Subtle vertical divider balanced between Remaining Time and Drain Slope
            NSColor.separatorColor.withAlphaComponent(0.26).setFill()
            NSRect(x: divX, y: summaryTop + 2, width: 0.5, height: 25).fill()

            // Left: Remaining time (2 lines)
            facetDrawText(
                q.leftTitle,
                NSRect(x: padLeft, y: summaryTop, width: leftW, height: 12),
                size: 9, color: .secondaryLabelColor, weight: .medium, mono: true
            )
            facetDrawText(
                q.leftValue,
                NSRect(x: padLeft, y: summaryTop + 13, width: leftW, height: 16),
                size: 12.5, color: .labelColor, weight: .semibold, mono: true
            )

            // Right: Drain slope (exact same 2-line height, dot + rating aligned inline to the right of the slope value)
            facetDrawText(
                q.rightTitle,
                NSRect(x: rightX, y: summaryTop, width: rightW, height: 12),
                size: 9, color: .secondaryLabelColor, weight: .medium
            )

            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            let valWidth = ceil((q.rightValue as NSString).size(withAttributes: [.font: valFont]).width)
            facetDrawText(
                q.rightValue,
                NSRect(x: rightX, y: summaryTop + 13, width: min(rightW, valWidth + 2), height: 16),
                size: 12.5, color: .labelColor, weight: .semibold, mono: true
            )

            if !q.rightBadge.isEmpty {
                let badgeX = rightX + valWidth + 6
                let availW = (bounds.width - padLeft) - badgeX
                if availW > 20 {
                    let dotRect = NSRect(x: badgeX, y: summaryTop + 18.5, width: 5, height: 5)
                    q.rightTint.setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                    facetDrawText(
                        q.rightBadge,
                        NSRect(x: badgeX + 8, y: summaryTop + 15, width: availW - 8, height: 13),
                        size: 9.5, color: .secondaryLabelColor, weight: .medium, mono: true
                    )
                }
            }
        }

        // Subtle separator below quick summary strip
        let topSepY: CGFloat = 43
        NSColor.separatorColor.withAlphaComponent(0.22).setFill()
        NSRect(x: padLeft, y: topSepY, width: bounds.width - padLeft * 2, height: 0.5).fill()

        // --- MIDDLE: Battery 24h (title directly above green bars) ---
        facetDrawText(
            "バッテリー · 24時間",
            NSRect(x: padLeft, y: topSepY + 6, width: bounds.width - 74, height: 14),
            size: 10, color: .secondaryLabelColor, weight: .medium
        )
        facetDrawText(
            "詳細 ›",
            NSRect(x: bounds.width - 54, y: topSepY + 6, width: 44, height: 14),
            size: 9.5, color: .tertiaryLabelColor, weight: .medium, align: .right
        )

        let batPlot = NSRect(x: padLeft, y: topSepY + 23, width: plotW, height: 64)
        drawGrid(in: batPlot, hSteps: 4, vSteps: 8)
        for (index, label) in ["100", "50", "0"].enumerated() {
            facetDrawText(
                label,
                NSRect(x: batPlot.maxX + 4, y: batPlot.minY + CGFloat(index) * batPlot.height / 2 - 5, width: 22, height: 11),
                size: 7.5, color: .tertiaryLabelColor, mono: true
            )
        }

        for bucket in filledBuckets {
            let fraction = (bucket.start.timeIntervalSince1970 - start) / 86_400
            guard (0..<1).contains(fraction) else { continue }
            let x = batPlot.minX + batPlot.width * CGFloat(fraction)
            let width = max(0.8, batPlot.width / 96 - 0.65)
            let height = max(1.0, batPlot.height * CGFloat(bucket.level))
            let barColor: NSColor = bucket.charging
                ? .systemGreen
                : (bucket.isSleep ? NSColor.systemGreen.withAlphaComponent(0.38) : .systemGreen)
            barColor.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: x, y: batPlot.maxY - height, width: width, height: height),
                xRadius: 0.75, yRadius: 0.75
            ).fill()
            if bucket.charging {
                NSColor.systemTeal.withAlphaComponent(0.11).setFill()
                NSRect(x: x, y: batPlot.minY, width: width + 0.65, height: batPlot.height).fill()
            }
        }
        if !available || filledBuckets.isEmpty {
            facetDrawText(
                available ? "履歴を記録中" : "バッテリーなし",
                NSRect(x: batPlot.minX + 3, y: batPlot.midY - 6, width: batPlot.width - 6, height: 14),
                size: 9, color: .secondaryLabelColor, align: .center
            )
        }

        // 画面オンの時間。パフォーマンス画面と同じく、1時間ごとの枠を青の濃さで示す。
        let slotW = batPlot.width / 24
        for index in 0..<24 {
            let hour = start + Double(index) * 3600
            let minutes = screenOnHours.first { abs($0.hourStart.timeIntervalSince1970 - hour) < 1800 }?.minutes ?? 0
            let color = minutes < 0.5
                ? NSColor.labelColor.withAlphaComponent(0.08)
                : NSColor.systemBlue.withAlphaComponent(0.18 + 0.82 * min(60, minutes) / 60)
            color.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: batPlot.minX + CGFloat(index) * slotW + 0.75, y: batPlot.maxY + 3, width: slotW - 1.5, height: 4),
                xRadius: 1.5, yRadius: 1.5
            ).fill()
        }

        // X-axis hour ticks (reuses cached formatter in TelemetryFormatting)
        for i in 0...4 {
            let date = Date(timeIntervalSince1970: start + Double(i) * 21_600)
            let label = i == 4 ? "現在" : TelemetryFormatting.hourOnly(date)
            facetDrawText(
                label,
                NSRect(x: batPlot.minX + CGFloat(i) * batPlot.width / 4 - 11, y: batPlot.maxY + 9, width: 22, height: 12),
                size: 8, color: .secondaryLabelColor, align: .center, mono: true
            )
        }
    }

    private func drawGrid(in plot: NSRect, hSteps: Int, vSteps: Int) {
        let grid = NSBezierPath()
        for index in 0...hSteps {
            let y = plot.minY + plot.height * CGFloat(index) / CGFloat(hSteps)
            grid.move(to: NSPoint(x: plot.minX, y: y))
            grid.line(to: NSPoint(x: plot.maxX, y: y))
        }
        for index in 0...vSteps {
            let x = plot.minX + plot.width * CGFloat(index) / CGFloat(vSteps)
            grid.move(to: NSPoint(x: x, y: plot.minY))
            grid.line(to: NSPoint(x: x, y: plot.maxY))
        }
        grid.lineWidth = 0.5
        NSColor.secondaryLabelColor.withAlphaComponent(0.15).setStroke()
        grid.stroke()
    }
}
