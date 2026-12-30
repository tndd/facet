import ApplicationServices
import CoreGraphics
import FacetCore

/// Manages hover-based Ctrl window move and Option window resize (no click required)
/// alongside click-drag compatibility on top of `WindowController`.
final class HoverWindowDragController {
    private enum HoverIntent: Equatable {
        case none
        case move
        case resize
    }

    private let windowController = WindowController()
    private var currentHoverIntent: HoverIntent = .none
    private var hoverStartCursor: CGPoint?
    private var hoverSuppressedByKey = false
    private var hoverFailedAtCursor: CGPoint?
    private var hoverFailedAtTime: TimeInterval = 0
    private var swallowedLeftMouseDown = false
    private var startedByClick = false

    var isIdle: Bool {
        currentHoverIntent == .none && !windowController.isActive
    }

    var isDragging: Bool {
        windowController.isActive
    }

    var hasActiveClickDrag: Bool {
        swallowedLeftMouseDown || (startedByClick && windowController.isActive)
    }

    func reset() {
        windowController.endDrag()
        currentHoverIntent = .none
        hoverStartCursor = nil
        hoverSuppressedByKey = false
        hoverFailedAtCursor = nil
        hoverFailedAtTime = 0
        swallowedLeftMouseDown = false
        startedByClick = false
    }

    func suppressForKeyPress() {
        hoverSuppressedByKey = true
        if windowController.isActive {
            windowController.endDrag()
        }
    }

    func updateIntent(for flags: CGEventFlags, config: WindowControlConfig) {
        let intent = desiredHoverIntent(flags: flags, config: config)
        if intent == .none {
            hoverSuppressedByKey = false
            hoverStartCursor = nil
            hoverFailedAtCursor = nil
            hoverFailedAtTime = 0
            currentHoverIntent = .none
            if windowController.isActive {
                windowController.endDrag()
                startedByClick = false
            }
        } else if intent != currentHoverIntent {
            hoverSuppressedByKey = false
            hoverStartCursor = nil
            hoverFailedAtCursor = nil
            hoverFailedAtTime = 0
            currentHoverIntent = intent
            if windowController.isActive {
                windowController.endDrag()
                startedByClick = false
            }
        }
    }

    /// Returns true if hover drag started and Eikana tap should be cancelled.
    @discardableResult
    func handleMouseMoved(cursor: CGPoint, flags: CGEventFlags, config: WindowControlConfig, now: TimeInterval) -> Bool {
        let intent = desiredHoverIntent(flags: flags, config: config)
        if intent == .none {
            if currentHoverIntent != .none || windowController.isActive {
                currentHoverIntent = .none
                hoverStartCursor = nil
                hoverFailedAtCursor = nil
                hoverFailedAtTime = 0
                windowController.endDrag()
                startedByClick = false
            }
            return false
        }

        guard !hoverSuppressedByKey else { return false }

        if intent != currentHoverIntent {
            currentHoverIntent = intent
            hoverStartCursor = cursor
            hoverFailedAtCursor = nil
            hoverFailedAtTime = 0
            windowController.endDrag()
            startedByClick = false
            return false
        }

        if windowController.isActive {
            windowController.updateDrag(to: cursor, now: now)
            return false
        }

        // Throttle retries after a failed hover resolution (e.g., over Desktop/Dock/excluded app)
        // to eliminate 120Hz synchronous AXUIElement + CGWindowList IPC storms.
        if let failedAt = hoverFailedAtCursor {
            let movedEnough = hypot(cursor.x - failedAt.x, cursor.y - failedAt.y) >= 24.0
            let cooledDown = (now - hoverFailedAtTime) >= 0.12
            guard movedEnough && cooledDown else { return false }
            hoverStartCursor = cursor
            hoverFailedAtCursor = nil
        }

        // Small 2pt dead-zone prevents accidental twitch when tapping Ctrl/Opt for shortcuts
        guard let start = hoverStartCursor else {
            hoverStartCursor = cursor
            return false
        }
        guard hypot(cursor.x - start.x, cursor.y - start.y) >= 2.0 else { return false }

        let started = windowController.beginDrag(
            at: start,
            isResize: (intent == .resize),
            excludedBundleIDs: config.excludedBundleIDs
        )
        if started {
            startedByClick = false
            hoverFailedAtCursor = nil
            windowController.updateDrag(to: cursor, now: now)
            return true
        } else {
            hoverFailedAtCursor = cursor
            hoverFailedAtTime = now
            return false
        }
    }

    func handleLeftMouseDown(at location: CGPoint, flags: CGEventFlags, config: WindowControlConfig) -> Bool {
        let intent = desiredHoverIntent(flags: flags, config: config)
        guard intent != .none else { return false }
        if windowController.isActive {
            swallowedLeftMouseDown = true
            startedByClick = true
            return true
        }
        let started = windowController.beginDrag(
            at: location,
            isResize: (intent == .resize),
            excludedBundleIDs: config.excludedBundleIDs
        )
        if started {
            swallowedLeftMouseDown = true
            startedByClick = true
        }
        return started
    }

    func handleLeftMouseDragged(to location: CGPoint, now: TimeInterval) -> Bool {
        guard windowController.isActive else { return false }
        windowController.updateDrag(to: location, now: now)
        return true
    }

    func handleLeftMouseUp() -> Bool {
        guard swallowedLeftMouseDown else { return false }
        swallowedLeftMouseDown = false
        if startedByClick && windowController.isActive {
            windowController.endDrag()
        }
        startedByClick = false
        return true
    }

    private func desiredHoverIntent(flags: CGEventFlags, config: WindowControlConfig) -> HoverIntent {
        if config.moveEnabled && modifierMatches(config.moveModifier, flags: flags) { return .move }
        if config.resizeEnabled && modifierMatches(config.resizeModifier, flags: flags) { return .resize }
        return .none
    }

    private func modifierMatches(_ key: ModifierKey, flags: CGEventFlags) -> Bool {
        let active = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        switch key {
        case .control: return active == .maskControl
        case .option:  return active == .maskAlternate
        case .command: return active == .maskCommand
        case .shift:   return active == .maskShift
        }
    }
}
