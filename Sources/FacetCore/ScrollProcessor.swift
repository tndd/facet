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
    private var lastHorizontalTriggerTime: TimeInterval = -100

    public init() {}

    public func process(
        isContinuousTrackpad: Bool,
        deltaY: Double,
        deltaX: Double,
        now: TimeInterval,
        config: ScrollConfig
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
        if config.horizontalSpaceSwitchEnabled, abs(deltaX) > 0.001, abs(deltaX) >= abs(deltaY) {
            let cooldown = Double(max(80, config.horizontalSpaceCooldownMs)) / 1000.0
            if now - lastHorizontalTriggerTime >= cooldown {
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

        let outY: Double
        let outX: Double
        switch config.scrollUnitMode {
        case .byLines:
            let lines = max(1.0, min(15.0, config.scrollLines))
            outY = unitDirection(deltaY) * signY * lines
            outX = unitDirection(deltaX) * signX * lines
        case .byPixels:
            let pixels = max(6.0, min(200.0, config.scrollPixels))
            outY = unitDirection(deltaY) * signY * pixels
            outX = unitDirection(deltaX) * signX * pixels
        case .multiplier:
            let speed = max(0.2, min(6.0, config.mouseScrollSpeed))
            outY = deltaY * signY * speed
            outX = deltaX * signX * speed
        }

        return ProcessedScroll(
            unitMode: config.scrollUnitMode,
            verticalDelta: outY,
            horizontalDelta: outX,
            trigger: .none,
            consumeEvent: false
        )
    }
}
