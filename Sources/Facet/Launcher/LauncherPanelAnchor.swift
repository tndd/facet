import AppKit

/// ランチャーの上端中央を固定する位置と、画面内に収めるための計算。
struct LauncherPanelAnchor: Equatable {
    /// 表示先の画面のうち、メニューバーと Dock を除いた範囲。
    let screen: NSRect
    let centerX: CGFloat
    let topY: CGFloat
    /// 大きさが変わったときに、下端がこれより下へ伸びないようにする高さ。
    let minY: CGFloat

    init(screen: NSRect, centerX: CGFloat, topY: CGFloat, minY: CGFloat) {
        self.screen = screen
        self.centerX = centerX
        self.topY = topY
        self.minY = minY
    }

    /// その画面で最初に開く位置。
    init(screen: NSRect) {
        self.init(screen: screen, centerX: screen.midX,
                  topY: screen.maxY - min(180, screen.height * 0.18), minY: screen.minY + 40)
    }

    @MainActor
    static func underMouse() -> LauncherPanelAnchor? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return screen.map { LauncherPanelAnchor(screen: $0.visibleFrame) }
    }

    /// 上端中央をそろえ、画面からはみ出す分だけずらした原点。
    func origin(for size: NSSize, keepingAbove floor: CGFloat = -.infinity) -> NSPoint {
        let minX = screen.minX + 16
        let maxX = max(minX, screen.maxX - size.width - 16)
        let lowest = screen.minY + 24
        let highest = max(lowest, screen.maxY - size.height - 16)
        return NSPoint(
            x: min(max(round(centerX - size.width / 2.0), minX), maxX),
            y: min(max(round(max(floor, topY - size.height)), lowest), highest)
        )
    }

    func terminalSize(_ metrics: LauncherLayoutMetrics) -> NSSize {
        NSSize(
            width: min(metrics.terminalPanelWidth, max(480, screen.width - 32)),
            height: min(metrics.terminalPanelHeight, max(280, screen.height - 48))
        )
    }

    /// 中央が 0.5pt ずれないよう、幅を偶数にそろえた大きさ。
    func evenTerminalSize(_ metrics: LauncherLayoutMetrics) -> NSSize {
        let size = terminalSize(metrics)
        return NSSize(width: round(size.width / 2.0) * 2.0, height: round(size.height))
    }
}
