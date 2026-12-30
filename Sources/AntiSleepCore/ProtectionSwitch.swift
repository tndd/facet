import Foundation

public struct ProtectionSwitchState: Equatable, Sendable {
    public let enabled: Bool
    public let protection: ProtectionStatus?
    public let restoreFailed: Bool
    public init(enabled: Bool, protection: ProtectionStatus?, restoreFailed: Bool = false) {
        self.enabled = enabled
        self.protection = protection
        self.restoreFailed = restoreFailed
    }
    /// Idle protection alone counts as active for visual feedback; lidProtected indicates full closed-lid protection.
    public var isActive: Bool {
        enabled && (protection?.idleProtected == true || protection?.lidProtected == true)
    }
    public var confirmedFull: Bool {
        enabled && protection?.idleProtected == true && protection?.lidProtected == true
    }
}

public final class ProtectionSwitch {
    public private(set) var enabled = false
    private var session: ProtectionSession?
    private var restoreFailed = false
    private let makeSession: () -> ProtectionSession

    public init(makeSession: @escaping () -> ProtectionSession) {
        self.makeSession = makeSession
    }

    public func reconcile() -> ProtectionSwitchState {
        guard enabled else { return state(nil) }
        if session == nil { session = makeSession() }
        return state(session?.reconcile())
    }

    public func setEnabled(_ requested: Bool) -> ProtectionSwitchState {
        restoreFailed = false
        if !requested, let session {
            let stopped = session.stop()
            self.session = nil
            enabled = false
            if !stopped {
                restoreFailed = true
                return state(ProtectionStatus(
                    idleProtected: false,
                    lidProtected: false,
                    detail: "スリープ設定の復元に失敗しました。必要に応じて再試行してください。"
                ))
            }
            return state(nil)
        }
        enabled = requested
        return reconcile()
    }

    public func shutdown() -> Bool {
        guard session?.stop() ?? true else { return false }
        session = nil
        enabled = false
        restoreFailed = false
        return true
    }

    private func state(_ protection: ProtectionStatus?) -> ProtectionSwitchState {
        ProtectionSwitchState(enabled: enabled, protection: protection, restoreFailed: restoreFailed)
    }
}
