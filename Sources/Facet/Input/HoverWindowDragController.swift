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

    var isIdle: Bool {
        currentHoverIntent == .none && !windowController.isActive
    }

    var isDragging: Bool {
        windowController.isActive
    }

    func reset() {
        windowController.endDrag()
        currentHoverIntent = .none
        hoverStartCursor = nil
        hoverSuppressedByKey = false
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
            currentHoverIntent = .none
            if windowController.isActive {
                windowController.endDrag()
            }
        } else if intent != currentHoverIntent {
            hoverSuppressedByKey = false
            hoverStartCursor = nil
            currentHoverIntent = intent
            if windowController.isActive {
                windowController.endDrag()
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
                windowController.endDrag()
            }
            return false
        }

        guard !hoverSuppressedByKey else { return false }

        if intent != currentHoverIntent {
            currentHoverIntent = intent
            hoverStartCursor = cursor
            windowController.endDrag()
            return false
        }

        if windowController.isActive {
            windowController.updateDrag(to: cursor, now: now)
            return false
        }

        // Small 2pt dead-zone prevents accidental twitch when tapping Ctrl/Opt for shortcuts
        guard let start = hoverStartCursor else {
            hoverStartCursor = cursor
            return false
        }
        guard hypot(cursor.x - start.x, cursor.y - start.y) >= 2.0 else { return false }

        _ = windowController.beginDrag(
            at: start,
            isResize: (intent == .resize),
            excludedBundleIDs: config.excludedBundleIDs
        )
        if windowController.isActive {
            windowController.updateDrag(to: cursor, now: now)
        }
        return true
    }

    func handleLeftMouseDown(at location: CGPoint, flags: CGEventFlags, config: WindowControlConfig) -> Bool {
        let intent = desiredHoverIntent(flags: flags, config: config)
        guard intent != .none else { return false }
        if windowController.isActive { return true }
        return windowController.beginDrag(
            at: location,
            isResize: (intent == .resize),
            excludedBundleIDs: config.excludedBundleIDs
        )
    }

    func handleLeftMouseDragged(to location: CGPoint, now: TimeInterval) -> Bool {
        guard windowController.isActive else { return false }
        windowController.updateDrag(to: location, now: now)
        return true
    }

    func handleLeftMouseUp() -> Bool {
        guard windowController.isActive && currentHoverIntent == .none else { return false }
        windowController.endDrag()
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
