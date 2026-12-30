import Foundation

public enum HorizontalScrollTrigger: Equatable, Sendable {
    case none
    case switchSpaceLeft
    case switchSpaceRight
}

public struct ProcessedScroll: Equatable, Sendable {
    public let unitMode: ScrollUnitMode
    public let verticalDelta: Double
    public let horizontalDelta: Double
    public let trigger: HorizontalScrollTrigger
    public let consumeEvent: Bool
}

/// LinearMouse-style mouse scroll processor supporting By Lines (default), By Pixels, and Multiplier modes,
/// plus debounced horizontal scroll -> Virtual Desktop (Spaces) switching.
public final class ScrollProcessor {
    private var lastHorizontalTriggerTime: TimeInterval?

    public init() {}

    /// Identifies Firefox / Gecko-based browsers (Zen Browser, Firefox, Waterfox, Floorp, LibreWolf, etc.)
    /// whose macOS Cocoa scroll handler (`nsChildView.mm`) ignores `PointDelta` and crawls under discrete `.byLines` events.
    public static func isGeckoBundleID(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
        return id.hasPrefix("app.zen-browser.")
            || id.hasPrefix("org.mozilla.firefox")
            || id.hasPrefix("org.mozilla.nightly")
            || id.hasPrefix("org.mozilla.librewolf")
            || id.hasPrefix("net.waterfox.")
            || id.hasPrefix("com.floorp.")
            || id == "org.torproject.torbrowser"
    }

    public func process(
        isContinuousTrackpad: Bool,
        deltaY: Double,
        deltaX: Double,
        now: TimeInterval,
        config: ScrollConfig,
        targetIsGecko: Bool = false,
        allowHorizontalSpaceSwitch: Bool = true
    ) -> ProcessedScroll {
        if isContinuousTrackpad {
            return ProcessedScroll(
                unitMode: .multiplier,
                verticalDelta: deltaY,
                horizontalDelta: deltaX,
                trigger: .none,
                consumeEvent: false
            )
        }

        // 1. Horizontal mouse scroll -> Virtual Desktop (Spaces) switching with debounce
        if allowHorizontalSpaceSwitch, config.horizontalSpaceSwitchEnabled, abs(deltaX) > 0.001, abs(deltaX) >= abs(deltaY) {
            let cooldown = Double(max(80, config.horizontalSpaceCooldownMs)) / 1000.0
            let ready = lastHorizontalTriggerTime.map { now - $0 >= cooldown } ?? true
            if ready {
                lastHorizontalTriggerTime = now
                let goRight = config.horizontalSpaceInvert ? (deltaX > 0) : (deltaX < 0)
                return ProcessedScroll(
                    unitMode: config.scrollUnitMode,
                    verticalDelta: 0,
                    horizontalDelta: 0,
                    trigger: goRight ? .switchSpaceRight : .switchSpaceLeft,
                    consumeEvent: true
                )
            }
            return ProcessedScroll(
                unitMode: config.scrollUnitMode,
                verticalDelta: 0,
                horizontalDelta: 0,
                trigger: .none,
                consumeEvent: true
            )
        }

        // 2. Vertical & horizontal external mouse scroll according to LinearMouse unit mode
        let signY: Double = config.reverseMouseVertical ? -1.0 : 1.0
        let signX: Double = config.reverseMouseHorizontal ? -1.0 : 1.0

        func unitDirection(_ d: Double) -> Double {
            if d > 0 { return 1.0 }
            if d < 0 { return -1.0 }
            return 0.0
        }

        let outMode: ScrollUnitMode
        let outY: Double
        let outX: Double
        switch config.scrollUnitMode {
        case .byLines:
            let lines = max(1.0, min(15.0, config.scrollLines))
            if targetIsGecko {
                // Convert discrete lines into precise pixels (~24 px/line) so Gecko/Zen Browser uses its
                // smooth high-precision `scrollingDeltaY` path at the exact same speed as Chromium/Safari.
                let px = lines * 24.0
                outMode = .byPixels
                outY = unitDirection(deltaY) * signY * px
                outX = unitDirection(deltaX) * signX * px
            } else {
                outMode = .byLines
                outY = unitDirection(deltaY) * signY * lines
                outX = unitDirection(deltaX) * signX * lines
            }
        case .byPixels:
            let pixels = max(6.0, min(200.0, config.scrollPixels))
            outMode = .byPixels
            outY = unitDirection(deltaY) * signY * pixels
            outX = unitDirection(deltaX) * signX * pixels
        case .multiplier:
            let speed = max(0.2, min(6.0, config.mouseScrollSpeed))
            outMode = .multiplier
            outY = deltaY * signY * speed
            outX = deltaX * signX * speed
        }

        return ProcessedScroll(
            unitMode: outMode,
            verticalDelta: outY,
            horizontalDelta: outX,
            trigger: .none,
            consumeEvent: false
        )
    }
}
