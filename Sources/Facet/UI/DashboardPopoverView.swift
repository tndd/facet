import AppKit
import MonitorCore

class FlippedNSView: NSView {
    override var isFlipped: Bool { true }
}

final class CardSurfaceView: FlippedNSView {
    var isClickable = false { didSet { window?.invalidateCursorRects(for: self) } }
    var onClick: (() -> Void)?

    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isClickable
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isClickable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard isClickable else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if isClickable { isHovered = true }
    }
    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
    }
    override func mouseDown(with event: NSEvent) {
        guard isClickable else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
    }
    override func mouseUp(with event: NSEvent) {
        guard isClickable else {
            super.mouseUp(with: event)
            return
        }
        let wasPressed = isPressed
        isPressed = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if wasPressed && inside {
            onClick?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        let fill: NSColor = dark
            ? NSColor(calibratedWhite: isHovered ? 0.16 : 0.13, alpha: 0.94)
            : NSColor.white.withAlphaComponent(isHovered ? 0.98 : 0.92)
        fill.setFill()
        path.fill()

        let stroke: NSColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.45)
            : (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08))
        stroke.setStroke()
        path.lineWidth = isHovered ? 0.9 : 0.5
        path.stroke()
    }
}

/// Control Center–style tinted capsule pill button for the popover footer.
final class ControlCenterPillButton: FlippedNSView {
    var title: String = "" { didSet { needsDisplay = true } }
    var symbolName: String = "" { didSet { needsDisplay = true } }
    var isActive: Bool = false { didSet { needsDisplay = true } }
    var activeTint: NSColor = .facetAntiSleepActive { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if wasPressed && inside { onClick?() }
    }

    private var cachedSymbolKey: String = ""
    private var cachedSymbolImage: NSImage?

    private func resolvedSymbolImage(fg: NSColor, dark: Bool) -> NSImage? {
        let key = "\(symbolName)|\(isActive)|\(dark)"
        if key == cachedSymbolKey { return cachedSymbolImage }
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [fg]))
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(symbolConfig)
        cachedSymbolKey = key
        cachedSymbolImage = img
        return img
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)

        let bg: NSColor
        if isActive {
            bg = activeTint.withAlphaComponent(isPressed ? 0.34 : (isHovered ? 0.28 : 0.20))
        } else {
            let baseAlpha: CGFloat = dark ? (isPressed ? 0.18 : (isHovered ? 0.13 : 0.08))
                                          : (isPressed ? 0.12 : (isHovered ? 0.08 : 0.05))
            bg = (dark ? NSColor.white : NSColor.black).withAlphaComponent(baseAlpha)
        }
        bg.setFill()
        path.fill()

        let border: NSColor = isActive
            ? activeTint.withAlphaComponent(0.45)
            : (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08))
        border.setStroke()
        path.lineWidth = 0.6
        path.stroke()

        let fg: NSColor = isActive ? activeTint : .labelColor
        let img = resolvedSymbolImage(fg: fg, dark: dark)

        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let titleAttr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let textSize = (title as NSString).size(withAttributes: titleAttr)
        let iconW: CGFloat = img != nil ? 13 : 0
        let gap: CGFloat = img != nil ? 5 : 0
        let totalW = iconW + gap + textSize.width
        let startX = max(8, (bounds.width - totalW) / 2)

        if let img {
            let iconRect = NSRect(x: startX, y: (bounds.height - 13) / 2, width: 13, height: 13)
            img.draw(in: iconRect)
        }

        let textRect = NSRect(
            x: startX + iconW + gap,
            y: (bounds.height - textSize.height) / 2 - 0.5,
            width: bounds.width - (startX + iconW + gap) - 6,
            height: textSize.height + 2
        )
        (title as NSString).draw(in: textRect, withAttributes: titleAttr)
    }
}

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

        // Align BOTH charts to the exact same 24h hour-aligned window so bars stack vertically!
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
                NSColor.systemTeal.setFill()
                NSRect(x: x, y: batPlot.maxY + 2, width: width + 0.65, height: 1.8).fill()
            }
        }
        if !available || filledBuckets.isEmpty {
            facetDrawText(
                available ? "履歴を記録中" : "バッテリーなし",
                NSRect(x: batPlot.minX + 3, y: batPlot.midY - 6, width: batPlot.width - 6, height: 14),
                size: 9, color: .secondaryLabelColor, align: .center
            )
        }

        // Subtle separator between Battery and Screen-On
        let sepY = batPlot.maxY + 9
        NSColor.separatorColor.withAlphaComponent(0.25).setFill()
        NSRect(x: padLeft, y: sepY, width: bounds.width - padLeft * 2, height: 0.5).fill()

        // --- BOTTOM: Screen-On Usage (Hourly Blue Bars, 0-60 min) ---
        let totalMins = screenOnHours
            .filter { $0.hourStart.timeIntervalSince1970 >= start && $0.hourStart.timeIntervalSince1970 < end }
            .reduce(0.0) { $0 + $1.minutes }
        let totalStr = "合計 \(TelemetryFormatting.duration(minutes: totalMins))"

        facetDrawText(
            "画面オンの使用状況",
            NSRect(x: padLeft, y: sepY + 6, width: 130, height: 14),
            size: 10, color: .secondaryLabelColor, weight: .medium
        )
        if totalMins >= 1 {
            facetDrawText(
                totalStr,
                NSRect(x: padLeft + 110, y: sepY + 6, width: bounds.width - padLeft * 2 - 110, height: 14),
                size: 9.5, color: .secondaryLabelColor, weight: .medium, align: .right, mono: true
            )
        }

        let scrPlot = NSRect(x: padLeft, y: sepY + 23, width: plotW, height: 46)
        drawGrid(in: scrPlot, hSteps: 2, vSteps: 8)
        for (index, label) in ["60分", "30分", "0分"].enumerated() {
            facetDrawText(
                label,
                NSRect(x: scrPlot.maxX + 3, y: scrPlot.minY + CGFloat(index) * scrPlot.height / 2 - 5, width: 24, height: 11),
                size: 7.2, color: .tertiaryLabelColor, mono: true
            )
        }

        let hourSlotW = scrPlot.width / 24.0
        let barGap: CGFloat = 2.0
        for bucket in screenOnHours {
            let fraction = (bucket.hourStart.timeIntervalSince1970 - start) / 86_400
            guard (0..<1).contains(fraction), bucket.minutes >= 0.5 else { continue }
            let x = scrPlot.minX + scrPlot.width * CGFloat(fraction) + barGap * 0.5
            let w = max(2.0, hourSlotW - barGap)
            let h = max(2.0, scrPlot.height * CGFloat(min(1.0, bucket.minutes / 60.0)))
            NSColor.systemBlue.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: x, y: scrPlot.maxY - h, width: w, height: h),
                xRadius: 1.8, yRadius: 1.8
            ).fill()
        }

        // Shared X-axis hour ticks at bottom (reuses cached formatter in TelemetryFormatting)
        for i in 0...4 {
            let date = Date(timeIntervalSince1970: start + Double(i) * 21_600)
            let label = i == 4 ? "現在" : TelemetryFormatting.hourOnly(date)
            facetDrawText(
                label,
                NSRect(x: scrPlot.minX + CGFloat(i) * scrPlot.width / 4 - 11, y: scrPlot.maxY + 5, width: 22, height: 12),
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

/// Control Center–styled compact click popover:
/// Compact horizontal bars + unified Battery card (Remaining Time / Drain Slope + 24h Battery & Screen-On) + capsule footer toggles.
final class DashboardPopoverView: FlippedNSView {
    static let size = NSSize(width: 282, height: 409)

    private let effect = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "Facet")
    private let settingsButton = NSButton()
    private let metricsSurface = CardSurfaceView()
    private let metricsBars = CompactMetricsBarsView(frame: .zero)
    private let chartSurface = CardSurfaceView()
    private let dualChart = BatteryAndScreenOnChartView(frame: .zero)
    private let antiSleepPill = ControlCenterPillButton()
    private let drawerPill = ControlCenterPillButton()

    var onSettings: (() -> Void)?
    var onOpenPerformance: (() -> Void)?
    var onOpenBattery: (() -> Void)?
    var onToggleAntiSleep: (() -> Void)?
    var onOpenDrawerSettings: (() -> Void)?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        addSubview(effect)

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        addSubview(titleLabel)

        let gearImg = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "設定")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium))
        settingsButton.image = gearImg
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.bezelStyle = .inline
        settingsButton.isBordered = false
        settingsButton.target = self
        settingsButton.action = #selector(settingsTapped)
        addSubview(settingsButton)

        metricsSurface.isClickable = true
        metricsSurface.onClick = { [weak self] in self?.onOpenPerformance?() }
        metricsSurface.addSubview(metricsBars)
        addSubview(metricsSurface)

        chartSurface.isClickable = true
        chartSurface.onClick = { [weak self] in (self?.onOpenBattery ?? self?.onOpenPerformance)?() }
        chartSurface.addSubview(dualChart)
        addSubview(chartSurface)

        antiSleepPill.onClick = { [weak self] in self?.onToggleAntiSleep?() }
        addSubview(antiSleepPill)

        drawerPill.symbolName = "menubar.rectangle"
        drawerPill.onClick = { [weak self] in self?.onOpenDrawerSettings?() }
        addSubview(drawerPill)

        updateControls(antiSleepOn: false, storedIconCount: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        effect.frame = bounds
        titleLabel.frame = NSRect(x: 13, y: 11, width: 140, height: 16)
        settingsButton.frame = NSRect(x: bounds.width - 32, y: 7, width: 24, height: 24)

        metricsSurface.frame = NSRect(x: 10, y: 34, width: bounds.width - 20, height: 89)
        metricsBars.frame = metricsSurface.bounds

        chartSurface.frame = NSRect(x: 10, y: 131, width: bounds.width - 20, height: 230)
        dualChart.frame = chartSurface.bounds

        let pillY: CGFloat = 369
        let pillH: CGFloat = 30
        antiSleepPill.frame = NSRect(x: 10, y: pillY, width: 152, height: pillH)
        drawerPill.frame = NSRect(x: 168, y: pillY, width: bounds.width - 178, height: pillH)
    }

    func update(
        snapshot: Snapshot,
        filledBuckets: [BatteryBucket],
        screenOnHours: [ScreenOnHourBucket],
        slopeStats: BatteryDrainSlopeStats
    ) {
        let cpuVal = snapshot.cpu ?? 0
        let gpuVal = snapshot.gpu ?? 0
        let memFrac = snapshot.memoryTotal > 0 ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) : 0
        let memText = snapshot.memoryTotal > 0
            ? String(
                format: "%.0f%% · %.1f / %.0f GB",
                memFrac * 100,
                Double(snapshot.memoryUsed) / 1_073_741_824,
                Double(snapshot.memoryTotal) / 1_073_741_824
            )
            : "—"

        metricsBars.rows = [
            .init(label: "CPU", valueText: snapshot.cpu.map { String(format: "%.0f%%", $0 * 100) } ?? "—", fraction: cpuVal, tint: TelemetryPalette.nsCpuTint),
            .init(label: "GPU", valueText: snapshot.gpu.map { String(format: "%.0f%%", $0 * 100) } ?? "—", fraction: gpuVal, tint: TelemetryPalette.nsGpuTint),
            .init(label: "メモリ", valueText: memText, fraction: memFrac, tint: TelemetryPalette.nsMemTint)
        ]

        dualChart.available = snapshot.battery != nil
        dualChart.now = snapshot.date
        dualChart.filledBuckets = filledBuckets
        dualChart.screenOnHours = screenOnHours
        dualChart.quickSummary = Self.makeBatteryQuickSummary(battery: snapshot.battery, slopeStats: slopeStats)
    }

    private static func makeBatteryQuickSummary(
        battery: BatteryReading?,
        slopeStats: BatteryDrainSlopeStats
    ) -> BatteryAndScreenOnChartView.QuickSummary {
        // Left: Remaining time (compact, 2 lines)
        let leftTitle: String
        let leftValue: String
        if let b = battery {
            let pctStr = "\(Int((b.level * 100).rounded()))%"
            leftTitle = b.charging ? "満充電 · \(pctStr)" : "残り · \(pctStr)"
            if let mins = b.timeRemainingMinutes, mins > 0 {
                let h = mins / 60
                let m = mins % 60
                if b.charging {
                    leftValue = h > 0 ? "\(h)時間\(m)分" : "\(m)分"
                } else {
                    leftValue = h > 0 ? "約 \(h)時間\(m)分" : "約 \(m)分"
                }
            } else if b.charging {
                leftValue = "充電中"
            } else if b.pluggedIn {
                leftValue = "電源接続"
            } else {
                leftValue = "計算中…"
            }
        } else {
            leftTitle = "電源"
            leftValue = "AC接続"
        }

        // Right: Drain slope + same-line colored dot & rating
        let rightTitle = slopeStats.isLiveSession ? "現在の勾配" : "直近の勾配"
        let rightValue: String
        let rightBadge: String
        let rightTint: NSColor
        if let rate = slopeStats.recentRatePerHour {
            rightValue = String(format: "-%.1f%%/時", rate)
            switch slopeStats.rating {
            case .low:
                rightBadge = "省電力"
                rightTint = .systemGreen
            case .normal:
                rightBadge = "いつも並み"
                rightTint = .systemBlue
            case .elevated:
                if let d = slopeStats.deltaPercentVsMedian, d >= 10 {
                    rightBadge = "速め +\(d)%"
                } else {
                    rightBadge = "やや速め"
                }
                rightTint = .systemOrange
            case .high:
                if let d = slopeStats.deltaPercentVsMedian, d >= 10 {
                    rightBadge = "速い +\(d)%"
                } else {
                    rightBadge = "消費速い"
                }
                rightTint = .systemRed
            case nil:
                rightBadge = ""
                rightTint = .secondaryLabelColor
            }
        } else {
            rightValue = "—"
            rightBadge = "収集中"
            rightTint = .secondaryLabelColor
        }

        return .init(
            leftTitle: leftTitle,
            leftValue: leftValue,
            rightTitle: rightTitle,
            rightValue: rightValue,
            rightBadge: rightBadge,
            rightTint: rightTint
        )
    }

    func updateControls(antiSleepOn: Bool, storedIconCount: Int) {
        let nextSymbol = antiSleepOn ? "bolt.shield.fill" : "moon.zzz.fill"
        let nextTitle = antiSleepOn ? "スリープ防止 ON" : "スリープ防止"
        if antiSleepPill.isActive != antiSleepOn { antiSleepPill.isActive = antiSleepOn }
        if antiSleepPill.symbolName != nextSymbol { antiSleepPill.symbolName = nextSymbol }
        if antiSleepPill.title != nextTitle { antiSleepPill.title = nextTitle }

        let nextDrawerTitle = storedIconCount > 0 ? "収納 (\(storedIconCount))" : "収納"
        if drawerPill.isActive { drawerPill.isActive = false }
        if drawerPill.title != nextDrawerTitle { drawerPill.title = nextDrawerTitle }
    }

    @objc private func settingsTapped() { onSettings?() }
}
