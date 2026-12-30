import Foundation

public enum EikanaSide: Equatable, Sendable {
    case leftCommand
    case rightCommand
}

public enum EikanaOutput: Equatable, Sendable {
    case eisu
    case kana
}

/// Pure, thread-safe-on-tap-thread state machine for ⌘英かな single-tap detection.
/// Left Command (keyCode 55 / 0x37) tap -> EISUU, Right Command (keyCode 54 / 0x36) tap -> KANA.
public final class EikanaStateMachine {
    public static let leftCommandKeyCode: UInt16 = 55
    public static let rightCommandKeyCode: UInt16 = 54

    private var activeCandidate: EikanaSide?
    private var pressedAt: TimeInterval = 0
    private var cancelled = false

    public init() {}

    /// Call whenever any non-modifier key, mouse button, scroll, or window drag occurs.
    public func cancelCurrentTap() {
        cancelled = true
        activeCandidate = nil
    }

    /// Process a `flagsChanged` event.
    /// - Parameters:
    ///   - keyCode: macOS virtual key code (55 = Left Cmd, 54 = Right Cmd)
    ///   - commandFlagPresent: whether `.maskCommand` is active in the event flags
    ///   - otherModifiersPresent: whether Ctrl / Option / Shift are active
    ///   - now: monotonic timestamp in seconds
    ///   - maxTapDuration: max hold duration in seconds to still count as a single tap
    ///   - swapLeftRight: optional reversal of left/right output
    public func handleFlagsChanged(
        keyCode: UInt16,
        commandFlagPresent: Bool,
        otherModifiersPresent: Bool,
        now: TimeInterval,
        maxTapDuration: TimeInterval,
        swapLeftRight: Bool = false
    ) -> EikanaOutput? {
        if otherModifiersPresent {
            cancelCurrentTap()
            return nil
        }

        let side: EikanaSide?
        if keyCode == Self.leftCommandKeyCode { side = .leftCommand }
        else if keyCode == Self.rightCommandKeyCode { side = .rightCommand }
        else { side = nil }

        guard let side else {
            cancelCurrentTap()
            return nil
        }

        if commandFlagPresent {
            // If already cancelled while Command stays held (e.g. both Cmd keys pressed and one released),
            // do not re-arm a new candidate until all Command keys are released.
            if cancelled {
                return nil
            }
            // If another Command was already held down, cancel (both Cmd keys pressed together)
            if activeCandidate != nil && activeCandidate != side {
                cancelCurrentTap()
                return nil
            }
            activeCandidate = side
            pressedAt = now
            return nil
        } else {
            // Command released
            defer {
                activeCandidate = nil
                cancelled = false
            }
            guard !cancelled, activeCandidate == side else { return nil }
            let elapsed = now - pressedAt
            guard elapsed >= 0, elapsed <= maxTapDuration else { return nil }

            switch (side, swapLeftRight) {
            case (.leftCommand, false), (.rightCommand, true):
                return .eisu
            case (.rightCommand, false), (.leftCommand, true):
                return .kana
            }
        }
    }
}
