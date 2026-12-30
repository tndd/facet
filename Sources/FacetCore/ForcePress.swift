import Foundation

/// 指の本数と筆圧は独立して届く。時刻は同一の単調時計を使う。
public struct ForcePress {
    public init() {}
    public private(set) var activeFingers: Int = 0
    private var lastTargetFingerCountTime: TimeInterval?
    public private(set) var currentStage: Int = 0
    public private(set) var currentPressure: Double = 0.0
    private var stage1HighPressureSince: TimeInterval?
    private var armed = true
    private var lastTriggerTime: TimeInterval?

    public mutating func touch(_ fingers: Int, config: ForceTouchConfig, now: Double) {
        let previousFingers = activeFingers
        activeFingers = fingers
        // Stamp on both entering and leaving target fingerCount so edge-only C callbacks
        // still preserve the 0.22s grace window when a finger lifts slightly during a deep press.
        if previousFingers == config.fingerCount || fingers == config.fingerCount {
            lastTargetFingerCountTime = now
        }
        if fingers == 0 {
            lastTargetFingerCountTime = nil
            currentStage = 0
            currentPressure = 0.0
            stage1HighPressureSince = nil
            armed = true
        }
    }

    /// True only when current finger count is at target or within the 0.22s grace window after leaving target.
    public func isCandidate(config cfg: ForceTouchConfig, now: Double) -> Bool {
        if activeFingers == cfg.fingerCount { return true }
        guard activeFingers == max(2, cfg.fingerCount - 1),
              let lastTarget = lastTargetFingerCountTime else { return false }
        return (now - lastTarget) <= 0.22
    }

    public mutating func press(stage: Int, pressure: Double, config cfg: ForceTouchConfig, now: Double) -> CuratedAction? {
        currentStage = stage
        currentPressure = pressure
        let recentMatch = isCandidate(config: cfg, now: now)
        if stage == 0 {
            armed = true
            stage1HighPressureSince = nil
            return nil
        }

        // Track sustained max-pressure in Stage 1 (covers apps/surfaces where macOS doesn't promote 3-finger click to Stage 2!)
        var sustainedStage1DeepPress = false
        if stage == 1 && pressure >= 0.90 && recentMatch {
            if let since = stage1HighPressureSince {
                if now - since >= 0.14 { sustainedStage1DeepPress = true }
            } else {
                stage1HighPressureSince = now
            }
        } else {
            stage1HighPressureSince = nil
        }

        let requiredStage = max(1, min(2, cfg.requiredStage))
        let threshold = max(0.0, min(0.85, cfg.pressureThreshold))
        let triggered: Bool
        if requiredStage == 2 {
            // Fire IMMEDIATELY on Stage 2 transition (pressure resets to 0.0 at Stage 2 entry!)
            // OR if macOS caps a 3-finger hard press at Stage 1 with sustained pressure >= 0.90!
            triggered = (stage >= 2 && pressure >= threshold) || sustainedStage1DeepPress
        } else {
            triggered = (stage >= 1 && pressure >= max(0.15, threshold))
        }

        let cooldown = Double(max(300, cfg.cooldownMs)) / 1000.0
        let cooledDown = lastTriggerTime.map { now - $0 >= cooldown } ?? true
        if cfg.enabled, recentMatch, triggered, armed, cooledDown {
            armed = false
            lastTriggerTime = now
            stage1HighPressureSince = nil
            return cfg.action
        }
        return nil
    }
}
