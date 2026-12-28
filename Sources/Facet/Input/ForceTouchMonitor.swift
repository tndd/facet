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
    static let gestureType: UInt32 = 29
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
        if let pressureTap { return CGEvent.tapIsEnabled(tap: pressureTap) }
        return globalPressureMonitor != nil && localPressureMonitor != nil
    }
    #endif

    var usesGestureTap: Bool { pressureTap != nil }

    /// スクロールなども同じ番号なので、候補外では AppKit への変換を省く。
    private var needsPressure: Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveTelemetryActive || detector.activeFingers >= max(1, config.fingerCount - 1)
    }

    private func installPressureMonitorsIfNeeded() {
        guard pressureTap == nil else { return }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<ForceTouchMonitor>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = monitor.pressureTap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if type.rawValue == ForceTouchMonitor.gestureType, monitor.needsPressure,
                      let pressure = NSEvent(cgEvent: event), pressure.type == .pressure {
                monitor.handlePressureEvent(stage: pressure.stage, pressure: Double(pressure.pressure))
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << Self.gestureType,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) {
            pressureTap = tap
            pressureSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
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

    private func removePressureMonitors() {
        if let tap = pressureTap {
            CFMachPortInvalidate(tap)
            pressureTap = nil
        }
        if let source = pressureSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            pressureSource = nil
        }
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
