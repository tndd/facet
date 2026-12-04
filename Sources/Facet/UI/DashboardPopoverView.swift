import AppKit
import MonitorCore

class FlippedNSView: NSView {
    override var isFlipped: Bool { true }
}

final class CardSurfaceView: FlippedNSView {
    var solidBackground = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        let fill = solidBackground
            ? (dark ? NSColor(calibratedWhite: 0.13, alpha: 0.92) : NSColor.white.withAlphaComponent(0.92))
            : (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.white.withAlphaComponent(0.68))
        fill.setFill()
        path.fill()
        let stroke = dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)
        stroke.setStroke()
        path.lineWidth = 0.5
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
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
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
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(symbolConfig)

        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let titleAttr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let textSize = (title as NSString).size(withAttributes: titleAttr)
        let iconW: CGFloat = img != nil ? 13 : 0
        let gap: CGFloat = img != nil ? 5 : 0
        let totalW = iconW + gap + textSize.width
        let startX = max(8, (bounds.width - totalW) / 2)

        if let img {
            let tinted = img.copy() as? NSImage ?? img
            tinted.isTemplate = true
            let iconRect = NSRect(x: startX, y: (bounds.height - 13) / 2, width: 13, height: 13)
            NSGraphicsContext.saveGraphicsState()
            let rep = NSImage(size: iconRect.size, flipped: false) { r in
                tinted.draw(in: r)
                fg.set()
                r.fill(using: .sourceAtop)
                return true
            }
            rep.draw(in: iconRect)
            NSGraphicsContext.restoreGraphicsState()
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

final class ArcGaugeView: FlippedNSView {
    let label: String
    let tint: NSColor
    var value: Double? { didSet { needsDisplay = true } }
    var detail: String = "" { didSet { needsDisplay = true } }

    init(label: String, tint: NSColor) {
        self.label = label
        self.tint = tint
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: 31)
        let radius: CGFloat = 26
        func arc(_ fraction: Double, color: NSColor) {
            let path = NSBezierPath()
            let segments = max(2, Int(80 * fraction))
            for i in 0...segments {
                let angle = (135 + 270 * fraction * Double(i) / Double(segments)) * .pi / 180
                let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                if i == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.lineWidth = 4.0
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }
        arc(1, color: .secondaryLabelColor.withAlphaComponent(0.14))
        if let value, value > 0 { arc(min(1, value), color: tint) }
        facetDrawText(value.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                    NSRect(x: 0, y: 20, width: bounds.width, height: 24),
                    size: 16.5, weight: .semibold, align: .center, mono: true)
        facetDrawText(label, NSRect(x: 0, y: 55, width: bounds.width, height: 15), size: 10.5, weight: .medium, align: .center)
        if !detail.isEmpty {
            facetDrawText(detail, NSRect(x: 0, y: 70, width: bounds.width, height: 12),
                        size: 8.5, color: .secondaryLabelColor, align: .center, mono: true)
        }
    }
}

final class BatteryHistoryChartView: FlippedNSView {
    var samples: [BatterySample] = [] { didSet { needsDisplay = true } }
    var available = true { didSet { needsDisplay = true } }
    var now = Date()

    override func draw(_ dirtyRect: NSRect) {
        facetDrawText("バッテリー · 24時間", NSRect(x: 9, y: 8, width: bounds.width - 18, height: 15), size: 10.5, color: .secondaryLabelColor, weight: .medium)
        let plot = NSRect(x: 9, y: 30, width: bounds.width - 35, height: bounds.height - 54)
        let grid = NSBezierPath()
        for index in 0...4 {
            let y = plot.minY + plot.height * CGFloat(index) / 4
            grid.move(to: NSPoint(x: plot.minX, y: y)); grid.line(to: NSPoint(x: plot.maxX, y: y))
        }
        for index in 0...8 {
            let x = plot.minX + plot.width * CGFloat(index) / 8
            grid.move(to: NSPoint(x: x, y: plot.minY)); grid.line(to: NSPoint(x: x, y: plot.maxY))
        }
        grid.lineWidth = 0.5
        NSColor.secondaryLabelColor.withAlphaComponent(0.16).setStroke()
        grid.stroke()
        for (index, label) in ["100", "50", "0"].enumerated() {
            facetDrawText(label, NSRect(x: plot.maxX + 3, y: plot.minY + CGFloat(index) * plot.height / 2 - 5, width: 23, height: 11),
                        size: 7.5, color: .tertiaryLabelColor, mono: true)
        }
        let end = ceil(now.timeIntervalSince1970 / 900) * 900
        let start = end - 86400
        let formatter = DateFormatter(); formatter.dateFormat = "HH"
        for i in 0...4 {
            let date = Date(timeIntervalSince1970: start + Double(i) * 21600)
            facetDrawText(formatter.string(from: date),
                        NSRect(x: plot.minX + CGFloat(i) * plot.width / 4 - 8, y: plot.maxY + 9, width: 16, height: 12),
                        size: 8, color: .secondaryLabelColor, align: .center, mono: true)
        }
        for bucket in BatteryHistory.bucketsFilled(samples, now: now) {
            let fraction = (bucket.start.timeIntervalSince1970 - start) / 86400
            guard (0..<1).contains(fraction) else { continue }
            let x = plot.minX + plot.width * fraction
            let width = max(0.7, plot.width / 96 - 0.65)
            let height = plot.height * bucket.level
            let barColor: NSColor = bucket.charging
                ? .systemGreen
                : (bucket.isSleep ? NSColor.systemGreen.withAlphaComponent(0.42) : .systemGreen)
            barColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: plot.maxY - height, width: width, height: height),
                         xRadius: 0.75, yRadius: 0.75).fill()
            if bucket.charging {
                NSColor.systemTeal.withAlphaComponent(0.11).setFill()
                NSRect(x: x, y: plot.minY, width: width + 0.65, height: plot.height).fill()
                NSColor.systemTeal.setFill()
                NSRect(x: x, y: plot.maxY + 3, width: width + 0.65, height: 2).fill()
            }
        }
        if !available || samples.isEmpty {
            facetDrawText(available ? "履歴を記録中" : "バッテリーなし",
                        NSRect(x: plot.minX + 3, y: plot.midY - 6, width: plot.width - 6, height: 14),
                        size: 9.5, color: .secondaryLabelColor, align: .center)
        }
    }
}

/// Control Center–styled compact click popover:
/// 3 arc gauges + 24h battery chart + tinted capsule quick toggles at the bottom.
final class DashboardPopoverView: FlippedNSView {
    static let size = NSSize(width: 272, height: 312)

    private let effect = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "Facet")
    private let settingsButton = NSButton()
    private let gauges = [
        ArcGaugeView(label: "CPU", tint: .facetCpuTint),
        ArcGaugeView(label: "GPU", tint: .facetGpuTint),
        ArcGaugeView(label: "メモリ", tint: .facetMemoryTint)
    ]
    private let batterySurface = CardSurfaceView()
    private let batteryChart = BatteryHistoryChartView(frame: .zero)
    private let antiSleepPill = ControlCenterPillButton()
    private let drawerPill = ControlCenterPillButton()

    var onSettings: (() -> Void)?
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

        gauges.forEach(addSubview)

        batterySurface.solidBackground = true
        batterySurface.addSubview(batteryChart)
        addSubview(batterySurface)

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
        for (i, gauge) in gauges.enumerated() {
            gauge.frame = NSRect(x: (bounds.width - 246) / 2 + CGFloat(i) * 82, y: 35, width: 82, height: 84)
        }
        batterySurface.frame = NSRect(x: 10, y: 126, width: bounds.width - 20, height: 134)
        batteryChart.frame = batterySurface.bounds

        let pillY: CGFloat = 270
        let pillH: CGFloat = 30
        antiSleepPill.frame = NSRect(x: 10, y: pillY, width: 146, height: pillH)
        drawerPill.frame = NSRect(x: 162, y: pillY, width: bounds.width - 172, height: pillH)
    }

    func update(snapshot: Snapshot, history: BatteryHistory) {
        gauges[0].value = snapshot.cpu
        gauges[1].value = snapshot.gpu
        gauges[2].value = snapshot.memoryTotal > 0 ? Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal) : nil
        gauges[2].detail = snapshot.memoryTotal > 0
            ? String(format: "%.1f / %.0f GB", Double(snapshot.memoryUsed) / 1_073_741_824, Double(snapshot.memoryTotal) / 1_073_741_824)
            : ""
        batteryChart.available = snapshot.battery != nil
        batteryChart.now = snapshot.date
        batteryChart.samples = history.samples
    }

    func updateControls(antiSleepOn: Bool, storedIconCount: Int) {
        antiSleepPill.isActive = antiSleepOn
        antiSleepPill.symbolName = antiSleepOn ? "bolt.shield.fill" : "moon.zzz.fill"
        antiSleepPill.title = antiSleepOn ? "スリープ防止 ON" : "スリープ防止"

        drawerPill.isActive = false
        drawerPill.title = storedIconCount > 0 ? "収納 (\(storedIconCount))" : "収納"
    }

    @objc private func settingsTapped() { onSettings?() }
}
