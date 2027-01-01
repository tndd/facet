import AppKit
import MonitorCore
import SwiftUI

/// Control Center–styled compact click popover:
/// Compact horizontal bars + sound card + Battery card (Remaining Time / Drain Slope + 24h Battery) with capsule toggles on top.
final class DashboardPopoverView: FlippedNSView {
    static let width: CGFloat = 282
    private static let soundPadding: CGFloat = 9
    private var soundHeight: CGFloat = 31
    private var soundContentHeight: CGFloat = 400
    private lazy var soundMotion = HeightMotion(view: self) { [weak self] in self?.applySoundHeight($0) }
    /// 高さはサウンド欄の内容（アプリの数など）で変わる。
    var size: NSSize {
        NSSize(width: Self.width, height: 341 + soundHeight)
    }
    var onSizeChange: (() -> Void)?

    private let soundSurface = CardSurfaceView()
    /// 開閉で隠れる部分を切り取る枠。中身の大きさは変えない。
    private let soundClip = FlippedNSView()
    private var soundHost: NSView?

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
        super.init(frame: .zero)
        setFrameSize(size)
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

        addSubview(soundSurface)

        chartSurface.isClickable = true
        chartSurface.onClick = { [weak self] in (self?.onOpenBattery ?? self?.onOpenPerformance)?() }
        chartSurface.addSubview(dualChart)
        addSubview(chartSurface)

        antiSleepPill.isToggle = true
        antiSleepPill.accessibilityName = "スリープ防止"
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

        let pillY: CGFloat = 34
        let pillH: CGFloat = 30
        antiSleepPill.frame = NSRect(x: 10, y: pillY, width: 152, height: pillH)
        drawerPill.frame = NSRect(x: 168, y: pillY, width: bounds.width - 178, height: pillH)

        soundSurface.frame = NSRect(x: 10, y: pillY + pillH + 8, width: bounds.width - 20, height: soundHeight)
        soundClip.frame = soundSurface.bounds.insetBy(dx: 0, dy: Self.soundPadding)
        let hostFrame = NSRect(x: 0, y: 0, width: soundSurface.bounds.width, height: soundContentHeight)
        if let soundHost, soundHost.frame != hostFrame { soundHost.frame = hostFrame }

        metricsSurface.frame = NSRect(x: 10, y: soundSurface.frame.maxY + 8, width: bounds.width - 20, height: 89)
        metricsBars.frame = metricsSurface.bounds

        chartSurface.frame = NSRect(x: 10, y: metricsSurface.frame.maxY + 8, width: bounds.width - 20, height: 154)
        dualChart.frame = chartSurface.bounds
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
        let summary = Self.makeBatteryQuickSummary(battery: snapshot.battery, slopeStats: slopeStats)
        dualChart.quickSummary = summary

        metricsSurface.setAccessibilityLabel(
            (["パフォーマンスを開く"] + metricsBars.rows.map { "\($0.label) \($0.valueText)" }).joined(separator: "、"))
        chartSurface.setAccessibilityLabel(
            ["バッテリーの詳細を開く", summary.leftTitle, summary.leftValue,
             summary.rightTitle, summary.rightValue, summary.rightBadge]
                .filter { !$0.isEmpty }.joined(separator: "、"))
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

    func installSoundCard(state: AppState) {
        let card = SoundPopoverCard(state: state, store: state.soundStore) { [weak self] visible, full in
            DispatchQueue.main.async { self?.setSoundHeight(visible: visible, full: full) }
        }
        let host = NSHostingView(rootView: card)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: Self.width - 20, height: soundContentHeight)
        soundClip.clipsToBounds = true
        soundClip.addSubview(host)
        soundSurface.addSubview(soundClip)
        soundHost = host
        needsLayout = true
    }

    private func setSoundHeight(visible: CGFloat, full: CGFloat) {
        guard visible > 0 else { return }
        if soundContentHeight != ceil(full) {
            soundContentHeight = ceil(full)
            needsLayout = true
        }
        soundMotion.move(from: soundHeight, to: ceil(visible) + Self.soundPadding * 2)
    }

    private func applySoundHeight(_ height: CGFloat) {
        guard height != soundHeight else { return }
        soundHeight = height
        setFrameSize(size)
        needsLayout = true
        onSizeChange?()
    }

    func updateControls(antiSleepOn: Bool, storedIconCount: Int) {
        let nextSymbol = antiSleepOn ? "cup.and.saucer.fill" : "cup.and.saucer"
        let nextTitle = antiSleepOn ? "スリープ防止中" : "スリープ防止"
        if antiSleepPill.isActive != antiSleepOn { antiSleepPill.isActive = antiSleepOn }
        if antiSleepPill.symbolName != nextSymbol { antiSleepPill.symbolName = nextSymbol }
        if antiSleepPill.title != nextTitle { antiSleepPill.title = nextTitle }

        let nextDrawerTitle = storedIconCount > 0 ? "収納 (\(storedIconCount))" : "収納"
        if drawerPill.isActive { drawerPill.isActive = false }
        if drawerPill.title != nextDrawerTitle { drawerPill.title = nextDrawerTitle }
    }

    @objc private func settingsTapped() { onSettings?() }
}
