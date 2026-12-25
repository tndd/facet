import CoreGraphics
import FacetCore

/// Single source of truth for floating Launcher dimensions, shared between
/// `LauncherView` and `LauncherPanelController`.
struct LauncherLayoutMetrics {
    /// Physical baseline multiplier so `windowScale == 1.0` (100%) matches the refined comfortable size.
    static let baseScale: CGFloat = 1.2
    /// Sleek narrower base width (at 100%, `520 * 1.2 = 624pt`).
    static let baseWidth: CGFloat = 520

    let windowScale: Double
    let widthScale: Double
    let terminalWidth: Double
    let terminalHeight: Double

    init(
        windowScale: Double,
        widthScale: Double,
        terminalWidth: Double = 820,
        terminalHeight: Double = 520
    ) {
        self.windowScale = windowScale
        self.widthScale = widthScale
        self.terminalWidth = max(540, min(1440, terminalWidth))
        self.terminalHeight = max(320, min(960, terminalHeight))
    }

    var scale: CGFloat { CGFloat(windowScale) * Self.baseScale }
    var panelWidth: CGFloat { round(Self.baseWidth * scale * CGFloat(widthScale)) }
    var initialPanelHeight: CGFloat { round(60 * scale) }
    var headerHeight: CGFloat { round(56 * scale) }
    var clipboardBodyHeight: CGFloat { round(320 * scale) }
    var noteHintHeight: CGFloat { round(38 * scale) }
    var terminalPanelWidth: CGFloat { round(CGFloat(terminalWidth)) }
    var terminalPanelHeight: CGFloat { round(CGFloat(terminalHeight)) }

    func listHeight(resultCount: Int, maxVisibleResults: Int) -> CGFloat {
        let count = max(1, min(resultCount, maxVisibleResults))
        return CGFloat(count) * round(48 * scale) + round(12 * scale)
    }

    func fallbackPanelHeight(mode: LauncherSearchMode, resultCount: Int, maxVisibleResults: Int) -> CGFloat {
        switch mode {
        case .clipboard:
            return headerHeight + clipboardBodyHeight
        case .note:
            return headerHeight + noteHintHeight
        case .terminal:
            return terminalPanelHeight
        case .all, .files:
            if resultCount == 0 {
                return headerHeight
            }
            return headerHeight + listHeight(resultCount: resultCount, maxVisibleResults: maxVisibleResults)
        }
    }
}
