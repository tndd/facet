import AppKit
import CMultitouch
import FacetCore

/// macOS 15 の実機では NSEvent の pressure (34) は Quartz の gesture (29) で届く。
/// キーボード監視とは別に、フォースタッチ有効時だけ受動的に購読する。
final class ForceTouchMonitor {
    private let lock = NSLock()
    private var config: ForceTouchConfig
    private var onTrigger: (CuratedAction) -> Void

    private var detector = ForcePress()
    private var running = false
    private var asleep = false
    private var pressureTap: CFMachPort?
    private var pressureSource: CFRunLoopSource?
    private var pressureTapEnabled = false
    static let gestureType: UInt32 = 29
    private var globalPressureMonitor: Any?
    private var localPressureMonitor: Any?
    private(set) var attachedDeviceCount: Int32 = 0
    private var lastTelemetryTime: TimeInterval = 0
    private var lastTelemetryStage: Int = -1
    private var lastTelemetryPressure: Double = -1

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
        let shouldEnable = active || detector.activeFingers >= config.fingerCount
        lock.unlock()
        setPressureTapEnabled(shouldEnable)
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

        if attachedDeviceCount > 0 {
            installPressureMonitorsIfNeeded()
        }
    }

    /// Re-attempts upgrading fallback monitors to the Quartz gesture tap after permission is granted.
    func refreshPermissionsIfNeeded() {
        lock.lock()
        let active = running && !asleep && config.enabled
        let hasTap = pressureTap.map { CFMachPortIsValid($0) } ?? false
        lock.unlock()
        guard active, attachedDeviceCount > 0, !hasTap else { return }
        installPressureMonitorsIfNeeded()
    }

    #if DEBUG
    var pressureSubscriptionsActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        if let pressureTap { return CFMachPortIsValid(pressureTap) }
        return globalPressureMonitor != nil && localPressureMonitor != nil
    }
    #endif

    var usesGestureTap: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pressureTap != nil
    }

    /// スクロールなども同じ番号なので、候補外では AppKit への変換を省く。
    private func needsPressure(now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveTelemetryActive || detector.isCandidate(config: config, now: now)
    }

    private func setPressureTapEnabled(_ enable: Bool) {
        lock.lock()
        guard let tap = pressureTap, CFMachPortIsValid(tap), pressureTapEnabled != enable else {
            lock.unlock()
            return
        }
        pressureTapEnabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: tap, enable: enable)
    }

    private func installPressureMonitorsIfNeeded() {
        lock.lock()
        if let tap = pressureTap, CFMachPortIsValid(tap) {
            lock.unlock()
            return
        }
        let initialEnable = liveTelemetryActive || detector.activeFingers >= config.fingerCount
        lock.unlock()

        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<ForceTouchMonitor>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                monitor.reEnableTapIfExpected()
            } else if type.rawValue == ForceTouchMonitor.gestureType {
                let now = ProcessInfo.processInfo.systemUptime
                if monitor.needsPressure(now: now) {
                    if let pressure = NSEvent(cgEvent: event), pressure.type == .pressure {
                        monitor.handlePressureEvent(stage: pressure.stage, pressure: Double(pressure.pressure), now: now)
                    }
                } else {
                    monitor.setPressureTapEnabled(false)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << Self.gestureType,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) {
            // Upgrade succeeded: remove any fallback monitors first.
            removeFallbackMonitors()
            lock.lock()
            if let oldTap = pressureTap { CFMachPortInvalidate(oldTap) }
            if let oldSource = pressureSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource, .commonModes) }
            pressureTap = tap
            pressureSource = source
            pressureTapEnabled = initialEnable
            lock.unlock()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: initialEnable)
            return
        }

        // 入力監視権限がない場合にも自アプリ内での入力を維持する。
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

    private func reEnableTapIfExpected() {
        lock.lock()
        let tap = pressureTap
        let expected = pressureTapEnabled
        lock.unlock()
        if let tap, expected {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func removeFallbackMonitors() {
        if let globalPressureMonitor {
            NSEvent.removeMonitor(globalPressureMonitor)
            self.globalPressureMonitor = nil
        }
        if let localPressureMonitor {
            NSEvent.removeMonitor(localPressureMonitor)
            self.localPressureMonitor = nil
        }
    }

    private func removePressureMonitors() {
        lock.lock()
        let tap = pressureTap
        let source = pressureSource
        pressureTap = nil
        pressureSource = nil
        pressureTapEnabled = false
        lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        removeFallbackMonitors()
    }

    /// Pauses hardware multitouch callbacks while the display or system is asleep.
    func pauseForSleep() {
        lock.lock()
        asleep = true
        lock.unlock()
        stop()
    }

    func resumeFromSleep() {
        lock.lock()
        asleep = false
        lock.unlock()
        start()
    }

    func stop() {
        facet_multitouch_stop()
        lock.lock()
        running = false
        detector = ForcePress()
        lastTelemetryTime = 0
        lastTelemetryStage = -1
        lastTelemetryPressure = -1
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
        // Keep gesture tap dormant during normal 1-2 finger scrolling/pointing (zero WindowServer IPC!).
        // Enable only while candidate fingers (or live telemetry) are active.
        let wantTapEnabled = liveTelemetryActive || detector.isCandidate(config: config, now: now)
        lock.unlock()

        setPressureTapEnabled(wantTapEnabled)

        if let cb {
            DispatchQueue.main.async { cb(fingers, stage, pressure) }
        }
    }

    @discardableResult
    func handlePressureEvent(stage: Int, pressure: Double, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        guard running else { lock.unlock(); return false }
        let fingers = detector.activeFingers
        var cb: ((Int, Int, Double) -> Void)?
        if liveTelemetryActive, let callback = liveTelemetryCallback {
            // Throttle live UI telemetry to ~30Hz unless stage changed meaningfully.
            let stageChanged = stage != lastTelemetryStage
            let pressureChanged = abs(pressure - lastTelemetryPressure) >= 0.02
            if stageChanged || (pressureChanged && (now - lastTelemetryTime) >= 0.033) {
                lastTelemetryTime = now
                lastTelemetryStage = stage
                lastTelemetryPressure = pressure
                cb = callback
            }
        }
        let actionToFire = detector.press(stage: stage, pressure: pressure, config: config, now: now)
        let wantTapEnabled = liveTelemetryActive || detector.isCandidate(config: config, now: now)
        lock.unlock()

        if !wantTapEnabled {
            setPressureTapEnabled(false)
        }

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
