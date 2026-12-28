import Foundation

/// 指の本数と筆圧は独立して届く。時刻は同一の単調時計を使う。
public struct ForcePress {
    public init() {}
    public private(set) var activeFingers: Int = 0
    private var lastTargetFingerCountTime: TimeInterval = -100
    public private(set) var currentStage: Int = 0
    public private(set) var currentPressure: Double = 0.0
    private var stage1HighPressureSince: TimeInterval?
    private var armed = true
    private var lastTriggerTime: TimeInterval = -100

    public mutating func touch(_ fingers: Int, config: ForceTouchConfig, now: Double) {
        activeFingers = fingers
        if fingers == config.fingerCount {
            lastTargetFingerCountTime = now
        }
        if fingers == 0 {
            lastTargetFingerCountTime = -100
            currentStage = 0
            currentPressure = 0.0
            stage1HighPressureSince = nil
            armed = true
        }
    }

    public mutating func press(stage: Int, pressure: Double, config cfg: ForceTouchConfig, now: Double) -> CuratedAction? {
        currentStage = stage
        currentPressure = pressure
        let fingers = activeFingers
        let recentMatch = (fingers == cfg.fingerCount) || (fingers == max(2, cfg.fingerCount - 1) && (now - lastTargetFingerCountTime) <= 0.22)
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
        if cfg.enabled, recentMatch, triggered, armed, now - lastTriggerTime >= cooldown {
            armed = false
            lastTriggerTime = now
            stage1HighPressureSince = nil
            return cfg.action
        }
        return nil
    }
}
