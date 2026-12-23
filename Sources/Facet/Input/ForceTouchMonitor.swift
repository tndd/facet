import AppKit
import CMultitouch
import FacetCore

/// 3-Finger Force Touch detector:
/// 1. Tracks exact touching finger count from MultitouchSupport.framework with a 200ms finger-jitter grace window
///    (so minor finger lift/shift during a hard 3-finger press never breaks detection).
/// 2. Listens to hardware Force Touch `NSEvent.EventType.pressure` (both via CGEventTap type=34 and AppKit monitors).
/// 3. Fires IMMEDIATELY the instant `stage >= 2` (physical 2nd haptic Force Click) is reached!
///    Also supports Stage 1 high-pressure fallback when an app doesn't promote 3-finger presses to Stage 2
///    (e.g. if user presses hard into Stage 1 with `pressure >= 0.92` for ≥ 120ms while 3 fingers are down, or Stage 1 mode).
/// 4. NEVER triggers on light touch (`stage == 0`).
final class ForceTouchMonitor {
    private let lock = NSLock()
    private var config: ForceTouchConfig
    private var onTrigger: (CuratedAction) -> Void

    private var activeFingers: Int = 0
    private var lastTargetFingerCountTime: TimeInterval = -100
    private var currentStage: Int = 0
    private var currentPressure: Double = 0.0
    private var stage1HighPressureSince: TimeInterval?
    private var armed = true
    private var lastTriggerTime: TimeInterval = -100

    private var globalPressureMonitor: Any?
    private var localPressureMonitor: Any?
    private var tapDeliversPressure: Bool = false
    private(set) var attachedDeviceCount: Int32 = 0

    /// Live telemetry callback for Settings UI: (activeFingers, stage, pressure)
    private var liveTelemetryCallback: ((Int, Int, Double) -> Void)?
    var onLiveTelemetry: ((Int, Int, Double) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return liveTelemetryCallback
        }
        set {
            lock.lock()
            liveTelemetryCallback = newValue
            lock.unlock()
        }
    }
    /// Gate UI telemetry main-thread dispatches to when the Keys & Gestures tab is actually visible (saves energy!).
    private var liveTelemetryActive: Bool = false

    func setLiveTelemetryActive(_ active: Bool) {
        lock.lock()
        liveTelemetryActive = active
        lock.unlock()
    }

    /// When InputEngine's CGEventTap is active, pressure events already arrive directly via CGEventType 34.
    /// Avoid installing duplicate NSEvent global/local pressure monitors to save wakeups & prevent double delivery.
    func setTapDeliversPressure(_ deliveredByTap: Bool) {
        tapDeliversPressure = deliveredByTap
        if deliveredByTap {
            removePressureMonitors()
        } else {
            lock.lock()
            let enabled = config.enabled
            lock.unlock()
            if enabled && attachedDeviceCount > 0 {
                installPressureMonitorsIfNeeded()
            }
        }
    }

    init(config: ForceTouchConfig, onTrigger: @escaping (CuratedAction) -> Void) {
        self.config = config
        self.onTrigger = onTrigger
    }

    deinit {
        stop()
    }

    func update(config: ForceTouchConfig) {
        lock.lock()
        let wasEnabled = self.config.enabled
        self.config = config
        lock.unlock()
        if config.enabled && !wasEnabled {
            start()
        } else if !config.enabled && wasEnabled {
            stop()
        }
    }

    func start() {
        lock.lock()
        let enabled = config.enabled
        lock.unlock()
        guard enabled else { return }

        let ptr = Unmanaged.passUnretained(self).toOpaque()
        attachedDeviceCount = facet_multitouch_start({ frame, userInfo in
            guard let userInfo else { return }
            let monitor = Unmanaged<ForceTouchMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            monitor.handleTouchFrame(frame)
        }, ptr)

        if !tapDeliversPressure {
            installPressureMonitorsIfNeeded()
        } else {
            removePressureMonitors()
        }
    }

    private func installPressureMonitorsIfNeeded() {
        if globalPressureMonitor == nil {
            globalPressureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure) { [weak self] event in
                _ = self?.handlePressureEvent(stage: event.stage, pressure: Double(event.pressure))
            }
        }
        if localPressureMonitor == nil {
            localPressureMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
                _ = self?.handlePressureEvent(stage: event.stage, pressure: Double(event.pressure))
                return event
            }
        }
    }

    private func removePressureMonitors() {
        if let globalPressureMonitor {
            NSEvent.removeMonitor(globalPressureMonitor)
            self.globalPressureMonitor = nil
        }
        if let localPressureMonitor {
            NSEvent.removeMonitor(localPressureMonitor)
            self.localPressureMonitor = nil
        }
    }

    /// Pauses hardware multitouch callbacks while the display or system is asleep.
    func pauseForSleep() {
        facet_multitouch_stop()
        lock.lock()
        activeFingers = 0
        currentStage = 0
        currentPressure = 0.0
        stage1HighPressureSince = nil
        armed = true
        lock.unlock()
    }

    /// Resumes hardware multitouch callbacks after waking from display/system sleep.
    func resumeFromSleep() {
        start()
    }

    func stop() {
        facet_multitouch_stop()
        attachedDeviceCount = 0
        removePressureMonitors()
    }

    private func handleTouchFrame(_ frame: FacetTouchFrame) {
        let fingers = Int(frame.activeFingers)
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let changed = (fingers != activeFingers)
        activeFingers = fingers
        if fingers == config.fingerCount {
            lastTargetFingerCountTime = now
        }
        if fingers == 0 {
            currentStage = 0
            currentPressure = 0.0
            stage1HighPressureSince = nil
            armed = true
        }
        let stage = currentStage
        let pressure = currentPressure
        let cb = (changed && liveTelemetryActive) ? liveTelemetryCallback : nil
        lock.unlock()

        if let cb {
            DispatchQueue.main.async { cb(fingers, stage, pressure) }
        }
    }

    @discardableResult
    func handlePressureEvent(stage: Int, pressure: Double) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let cfg = config
        currentStage = stage
        currentPressure = pressure
        let fingers = activeFingers
        let recentMatch = (fingers == cfg.fingerCount) || (fingers >= max(2, cfg.fingerCount - 1) && (now - lastTargetFingerCountTime) <= 0.22)
        let cb = liveTelemetryActive ? liveTelemetryCallback : nil

        if stage == 0 {
            armed = true
            stage1HighPressureSince = nil
            lock.unlock()
            if let cb {
                DispatchQueue.main.async { cb(fingers, 0, 0.0) }
            }
            return false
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
        var actionToFire: CuratedAction?
        if cfg.enabled, recentMatch, triggered, armed, now - lastTriggerTime >= cooldown {
            armed = false
            lastTriggerTime = now
            stage1HighPressureSince = nil
            actionToFire = cfg.action
        }
        lock.unlock()

        if let cb {
            DispatchQueue.main.async { cb(fingers, stage, pressure) }
        }

        guard let action = actionToFire else { return false }

        DispatchQueue.main.async { [weak self] in
            // Tactile haptic confirmation just like BetterTouchTool!
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            self?.onTrigger(action)
        }
        return true
    }
}
