import AppKit
import MonitorCore

class FlippedNSView: NSView {
    override var isFlipped: Bool { true }
}

final class CardSurfaceView: FlippedNSView {
    var solidBackground = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        let fill = solidBackground
            ? (dark ? NSColor(calibratedWhite: 0.12, alpha: 1) : .white)
            : (dark ? NSColor.white.withAlphaComponent(0.04) : NSColor.white.withAlphaComponent(0.72))
        fill.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 0.5
        path.stroke()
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
            path.lineWidth = 3.5
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }
        arc(1, color: .secondaryLabelColor.withAlphaComponent(0.16))
        if let value, value > 0 { arc(min(1, value), color: tint) }
        facetDrawText(value.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                    NSRect(x: 0, y: 20, width: bounds.width, height: 24),
                    size: 17, weight: .medium, align: .center, mono: true)
        facetDrawText(label, NSRect(x: 0, y: 55, width: bounds.width, height: 15), size: 10, align: .center)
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
        facetDrawText("バッテリー · 24時間", NSRect(x: 7, y: 7, width: bounds.width - 14, height: 15), size: 10, weight: .medium)
        let plot = NSRect(x: 8, y: 29, width: bounds.width - 34, height: bounds.height - 53)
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
        NSColor.secondaryLabelColor.withAlphaComponent(0.18).setStroke()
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
        for bucket in BatteryHistory.buckets(samples, now: now) {
            let fraction = (bucket.start.timeIntervalSince1970 - start) / 86400
            guard (0..<1).contains(fraction) else { continue }
            let x = plot.minX + plot.width * fraction
            let width = max(0.6, plot.width / 96 - 0.65)
            let height = plot.height * bucket.level
            NSColor.systemGreen.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: plot.maxY - height, width: width, height: height),
                         xRadius: 0.5, yRadius: 0.5).fill()
            if bucket.charging {
                NSColor.systemGreen.withAlphaComponent(0.11).setFill()
                NSRect(x: x, y: plot.minY, width: width + 0.65, height: plot.height).fill()
                NSColor.systemGreen.setFill()
                NSRect(x: x, y: plot.maxY + 3, width: width + 0.65, height: 2).fill()
            }
        }
        if !available || samples.count < 3 {
            facetDrawText(available ? "履歴を記録中" : "バッテリーなし",
                        NSRect(x: plot.minX + 3, y: plot.midY - 6, width: plot.width - 6, height: 14),
                        size: 9, color: .secondaryLabelColor, align: .center)
        }
    }
}

/// MenuPup-inspired compact 256pt click popover:
/// Preserves the 3 arc gauges + 24h battery chart, and adds quick Anti-Sleep & MenuDrawer controls at the bottom.
final class DashboardPopoverView: FlippedNSView {
    static let size = NSSize(width: 264, height: 306)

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
    private let footerSurface = CardSurfaceView()
    private let antiSleepButton = NSButton()
    private let drawerButton = NSButton()

    var onSettings: (() -> Void)?
    var onToggleAntiSleep: (() -> Void)?
    var onOpenDrawerSettings: (() -> Void)?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        addSubview(effect)

        titleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        addSubview(titleLabel)

        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "設定")
        settingsButton.bezelStyle = .inline
        settingsButton.isBordered = false
        settingsButton.target = self
        settingsButton.action = #selector(settingsTapped)
        addSubview(settingsButton)

        gauges.forEach(addSubview)

        batterySurface.solidBackground = true
        batterySurface.addSubview(batteryChart)
        addSubview(batterySurface)

        addSubview(footerSurface)

        antiSleepButton.bezelStyle = .rounded
        antiSleepButton.font = .systemFont(ofSize: 11, weight: .medium)
        antiSleepButton.target = self
        antiSleepButton.action = #selector(antiSleepTapped)
        footerSurface.addSubview(antiSleepButton)

        drawerButton.bezelStyle = .rounded
        drawerButton.font = .systemFont(ofSize: 11, weight: .medium)
        drawerButton.target = self
        drawerButton.action = #selector(drawerTapped)
        footerSurface.addSubview(drawerButton)

        updateControls(antiSleepOn: false, storedIconCount: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        effect.frame = bounds
        titleLabel.frame = NSRect(x: 12, y: 11, width: 140, height: 15)
        settingsButton.frame = NSRect(x: bounds.width - 30, y: 7, width: 22, height: 22)
        for (i, gauge) in gauges.enumerated() {
            gauge.frame = NSRect(x: (bounds.width - 240) / 2 + CGFloat(i) * 80, y: 34, width: 80, height: 84)
        }
        batterySurface.frame = NSRect(x: 8, y: 124, width: bounds.width - 16, height: 132)
        batteryChart.frame = batterySurface.bounds
        footerSurface.frame = NSRect(x: 8, y: 264, width: bounds.width - 16, height: 34)
        antiSleepButton.frame = NSRect(x: 6, y: 4, width: 138, height: 26)
        drawerButton.frame = NSRect(x: 150, y: 4, width: footerSurface.bounds.width - 156, height: 26)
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
        antiSleepButton.title = antiSleepOn ? "● スリープ防止 ON" : "○ スリープ防止 OFF"
        antiSleepButton.contentTintColor = antiSleepOn ? .facetAntiSleepActive : nil
        drawerButton.title = storedIconCount > 0 ? "収納 (\(storedIconCount))" : "アイコン収納"
    }

    @objc private func settingsTapped() { onSettings?() }
    @objc private func antiSleepTapped() { onToggleAntiSleep?() }
    @objc private func drawerTapped() { onOpenDrawerSettings?() }
}
