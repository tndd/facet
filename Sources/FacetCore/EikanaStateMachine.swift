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

    private enum State {
        case idle
        case armed(side: EikanaSide, pressedAt: TimeInterval)
        case cancelledWhileHeld
    }

    private var state: State = .idle

    public init() {}

    /// Call whenever any non-modifier key, mouse button, scroll, or window drag occurs.
    /// Only cancels an in-progress Command tap; never poisons future taps when idle.
    public func cancelCurrentTap() {
        if case .armed = state {
            state = .cancelledWhileHeld
        }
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
        let side: EikanaSide?
        if keyCode == Self.leftCommandKeyCode { side = .leftCommand }
        else if keyCode == Self.rightCommandKeyCode { side = .rightCommand }
        else { side = nil }

        if !commandFlagPresent {
            // All Command keys are now released: always return to `.idle` so future taps never stall.
            let previous = state
            state = .idle
            guard !otherModifiersPresent,
                  let side,
                  case .armed(let armedSide, let pressedAt) = previous,
                  armedSide == side else {
                return nil
            }
            let elapsed = now - pressedAt
            guard elapsed >= 0, elapsed <= maxTapDuration else { return nil }

            switch (side, swapLeftRight) {
            case (.leftCommand, false), (.rightCommand, true):
                return .eisu
            case (.rightCommand, false), (.leftCommand, true):
                return .kana
            }
        }

        // Command is currently held.
        if otherModifiersPresent {
            state = .cancelledWhileHeld
            return nil
        }

        guard let side else {
            state = .cancelledWhileHeld
            return nil
        }

        switch state {
        case .idle:
            state = .armed(side: side, pressedAt: now)
        case .armed(let existingSide, _):
            if existingSide != side {
                // Both Command keys pressed together -> cancel until all Command keys are released.
                state = .cancelledWhileHeld
            } else {
                state = .armed(side: side, pressedAt: now)
            }
        case .cancelledWhileHeld:
            // Stay cancelled while Command remains held (e.g. partial release of one Cmd key
            // or releasing Shift while still holding Command).
            break
        }
        return nil
    }
}
