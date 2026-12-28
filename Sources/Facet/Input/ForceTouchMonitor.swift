import AppKit
import CMultitouch
import FacetCore

/// CGEventTap の作成成功は筆圧の受信を保証しない。筆圧は常に AppKit で受け取る。
final class ForceTouchMonitor {
    private let lock = NSLock()
    private var config: ForceTouchConfig
    private var onTrigger: (CuratedAction) -> Void

    private var detector = ForcePress()
    private var running = false
    private var asleep = false
    private var globalPressureMonitor: Any?
    private var localPressureMonitor: Any?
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
        let enabled = config.enabled && !asleep && !running
        if enabled { running = true }
        lock.unlock()
        guard enabled else { return }

        let ptr = Unmanaged.passUnretained(self).toOpaque()
        attachedDeviceCount = facet_multitouch_start({ frame, userInfo in
            guard let userInfo else { return }
            let monitor = Unmanaged<ForceTouchMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            monitor.handleTouchFrame(frame)
        }, ptr)

        installPressureMonitorsIfNeeded()
    }

    #if DEBUG
    var pressureSubscriptionsActive: Bool {
        globalPressureMonitor != nil && localPressureMonitor != nil
    }
    #endif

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
        asleep = true
        stop()
    }

    func resumeFromSleep() {
        asleep = false
        start()
    }

    func stop() {
        facet_multitouch_stop()
        lock.lock()
        running = false
        detector = ForcePress()
        lock.unlock()
        attachedDeviceCount = 0
        removePressureMonitors()
    }

    private func handleTouchFrame(_ frame: FacetTouchFrame) {
        let fingers = Int(frame.activeFingers)
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let changed = fingers != detector.activeFingers
        detector.touch(fingers, config: config, now: now)
        let stage = detector.currentStage
        let pressure = detector.currentPressure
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
        guard running else { lock.unlock(); return false }
        let fingers = detector.activeFingers
        let cb = liveTelemetryActive ? liveTelemetryCallback : nil
        let actionToFire = detector.press(stage: stage, pressure: pressure, config: config, now: now)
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
