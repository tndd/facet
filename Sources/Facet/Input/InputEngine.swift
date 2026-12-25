import AppKit
import ApplicationServices
import FacetCore

/// Single unified CGEventTap handling:
/// 1. Hover-based Ctrl window move & Alt window resize (`HoverWindowDragController`)
/// 2. ⌘英かな (Left/Right Command single tap -> EISUU/KANA via `EikanaStateMachine`)
/// 3. Custom F-key & Launcher/Clipboard hotkeys (`HotkeyRouter`)
/// 4. External Mouse Scroll & Horizontal Spaces (`ScrollEventHandler`)
/// 5. Hardware Force Touch pressure events (CGEventType 34) forwarded to `ForceTouchMonitor`
final class InputEngine {
    private let lock = NSLock()
    private var config: AppConfig
    private let actions: SystemActions
    private let hoverDrag = HoverWindowDragController()
    private let eikana = EikanaStateMachine()
    private let scrollHandler = ScrollEventHandler()
    let functionKeyMapper = FunctionKeyMapper()
    weak var forceTouchMonitor: ForceTouchMonitor?
    var onLauncherHotKey: (() -> Void)?
    var onClipboardHotKey: (() -> Void)?
    var onPotentialCopy: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var mouseMoveTap: CFMachPort?
    private var mouseMoveRunLoopSource: CFRunLoopSource?
    private var mouseMoveTapEnabled = false
    private var bypassForDrawer = false
    private var captureHandler: ((UInt16) -> Void)?
    private var frontmostBundleID: String?
    private var frontmostIsGecko = false
    private var appActivationObserver: NSObjectProtocol?

    var isTapActive: Bool { eventTap != nil }

    init(config: AppConfig, actions: SystemActions) {
        self.config = config
        self.actions = actions
    }

    deinit {
        stop()
    }

    func update(config: AppConfig) {
        lock.lock()
        self.config = config
        lock.unlock()
        functionKeyMapper.apply(config: config)
        let wantsMouseMoved = config.windowControl.moveEnabled || config.windowControl.resizeEnabled
        if !wantsMouseMoved {
            setMouseMoveTapEnabled(false)
        }
    }

    func setBypassForDrawer(_ bypassing: Bool) {
        lock.lock()
        bypassForDrawer = bypassing
        lock.unlock()
        if bypassing {
            setMouseMoveTapEnabled(false)
            if Thread.isMainThread {
                eikana.cancelCurrentTap()
                hoverDrag.reset()
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.eikana.cancelCurrentTap()
                    self?.hoverDrag.reset()
                }
            }
        }
    }

    func beginKeyCapture(_ handler: @escaping (UInt16) -> Void) {
        lock.lock()
        captureHandler = handler
        lock.unlock()
    }

    func cancelKeyCapture() {
        lock.lock()
        captureHandler = nil
        lock.unlock()
    }

    @discardableResult
    func start() -> Bool {
        lock.lock()
        let currentConfig = config
        lock.unlock()
        functionKeyMapper.apply(config: currentConfig)

        if eventTap != nil { return true }
        guard AXIsProcessTrusted() else { return false }

        // Keep mouseMoved OUT of the primary defaultTap mask so normal 120Hz+ cursor motion
        // never wakes Facet. A dedicated listen-only mouseMoved tap is enabled ONLY while
        // the configured move/resize modifier is actively held.
        var mask: CGEventMask = 0
        mask |= (1 << CGEventType.flagsChanged.rawValue)
        mask |= (1 << CGEventType.keyDown.rawValue)
        mask |= (1 << CGEventType.keyUp.rawValue)
        mask |= (1 << CGEventType.leftMouseDown.rawValue)
        mask |= (1 << CGEventType.leftMouseDragged.rawValue)
        mask |= (1 << CGEventType.leftMouseUp.rawValue)
        mask |= (1 << CGEventType.rightMouseDown.rawValue)
        mask |= (1 << CGEventType.otherMouseDown.rawValue)
        mask |= (1 << CGEventType.scrollWheel.rawValue)
        // NSEvent.EventType.pressure raw value = 34 (macOS Force Touch physical pressure)
        mask |= (1 << 34)

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<InputEngine>.fromOpaque(userInfo).takeUnretainedValue()
            return engine.handleEvent(type: type, event: event)
        }

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: context
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: context
        )

        guard let tap else { return false }
        eventTap = tap

        // Prepare disabled listen-only mouseMoved tap lazily for zero-cost idle cursor movement.
        let moveMask: CGEventMask = (1 << CGEventType.mouseMoved.rawValue)
        let moveCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<InputEngine>.fromOpaque(userInfo).takeUnretainedValue()
            return engine.handleMouseMovedEvent(type: type, event: event)
        }
        if let moveTap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: moveMask, callback: moveCallback, userInfo: context
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: moveMask, callback: moveCallback, userInfo: context
        ) {
            mouseMoveTap = moveTap
            let moveSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, moveTap, 0)
            mouseMoveRunLoopSource = moveSource
            if let moveSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), moveSource, .commonModes)
            }
            CGEvent.tapEnable(tap: moveTap, enable: false)
            mouseMoveTapEnabled = false
        }

        // Track frontmost app via notification (O(1) cached read in CGEventTap, zero per-event IPC)
        updateFrontmostApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if appActivationObserver == nil {
            appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.updateFrontmostApp(app?.bundleIdentifier)
            }
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let moveTap = mouseMoveTap {
            CGEvent.tapEnable(tap: moveTap, enable: false)
            CFMachPortInvalidate(moveTap)
            mouseMoveTap = nil
        }
        if let moveSource = mouseMoveRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), moveSource, .commonModes)
            mouseMoveRunLoopSource = nil
        }
        mouseMoveTapEnabled = false
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let obs = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivationObserver = nil
        }
        hoverDrag.reset()
        functionKeyMapper.resetSync()
    }

    private func setMouseMoveTapEnabled(_ enable: Bool) {
        lock.lock()
        guard let moveTap = mouseMoveTap, mouseMoveTapEnabled != enable else {
            lock.unlock()
            return
        }
        mouseMoveTapEnabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: moveTap, enable: enable)
    }

    private func handleMouseMovedEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let moveTap = mouseMoveTap, mouseMoveTapEnabled {
                CGEvent.tapEnable(tap: moveTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .mouseMoved else { return Unmanaged.passUnretained(event) }

        lock.lock()
        let bypassing = bypassForDrawer
        let cfg = config
        lock.unlock()

        if bypassing {
            setMouseMoveTapEnabled(false)
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if hoverDrag.handleMouseMoved(cursor: event.location, flags: event.flags, config: cfg.windowControl, now: now) {
            eikana.cancelCurrentTap()
        }
        if hoverDrag.isIdle {
            setMouseMoveTapEnabled(false)
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Unified Event Dispatch (Runs on Main RunLoop)

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == SystemActions.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let bypassing = bypassForDrawer
        let cfg = config
        let capture = captureHandler
        let frontBundle = frontmostBundleID
        let isGecko = frontmostIsGecko
        lock.unlock()

        if bypassing {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime

        if type == .keyDown, let capture {
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            lock.lock()
            captureHandler = nil
            lock.unlock()
            DispatchQueue.main.async { capture(code) }
            return nil
        }

        // Physical Force Touch pressure event (CGEventType rawValue == 34)
        if type.rawValue == 34 {
            if let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .pressure,
               let monitor = forceTouchMonitor {
                if monitor.handlePressureEvent(stage: nsEvent.stage, pressure: Double(nsEvent.pressure)) {
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event: event, config: cfg, frontmostBundleID: frontBundle, now: now)
            hoverDrag.updateIntent(for: event.flags, config: cfg.windowControl)
            setMouseMoveTapEnabled(!hoverDrag.isIdle)
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            return Unmanaged.passUnretained(event)

        case .keyDown:
            eikana.cancelCurrentTap()
            hoverDrag.suppressForKeyPress()
            setMouseMoveTapEnabled(false)
            if handleKeyDown(event: event, config: cfg) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            if HotkeyRouter.match(
                event: event,
                config: cfg,
                hardwareHandledKeyCodes: functionKeyMapper.hardwareHandledKeyCodes
            ) != nil {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            eikana.cancelCurrentTap()
            if hoverDrag.handleLeftMouseDown(at: event.location, flags: event.flags, config: cfg.windowControl) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDragged:
            if hoverDrag.handleLeftMouseDragged(to: event.location, now: now) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            if hoverDrag.handleLeftMouseUp() {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseDown, .otherMouseDown:
            eikana.cancelCurrentTap()
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            eikana.cancelCurrentTap()
            return scrollHandler.handle(
                event: event,
                config: cfg.scroll,
                now: now,
                targetIsGecko: isGecko
            ) { [weak self] action in
                DispatchQueue.main.async { self?.actions.perform(action) }
            }

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleFlagsChanged(event: CGEvent, config: AppConfig, frontmostBundleID: String?, now: TimeInterval) {
        guard config.eikana.enabled else { return }
        if !config.eikana.excludedBundleIDs.isEmpty,
           let frontmostBundleID,
           config.eikana.excludedBundleIDs.contains(frontmostBundleID) {
            eikana.cancelCurrentTap()
            return
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let cmdDown = flags.contains(.maskCommand)
        let others = !flags.intersection([.maskControl, .maskAlternate, .maskShift]).isEmpty
        let maxDur = Double(max(100, config.eikana.maxTapDurationMs)) / 1000.0

        if let out = eikana.handleFlagsChanged(
            keyCode: keyCode,
            commandFlagPresent: cmdDown,
            otherModifiersPresent: others,
            now: now,
            maxTapDuration: maxDur,
            swapLeftRight: config.eikana.swapLeftRight
        ) {
            let action: CuratedAction = (out == .eisu) ? .eisu : .kana
            DispatchQueue.main.async { [weak self] in
                self?.actions.perform(action)
            }
        }
    }

    private func handleKeyDown(event: CGEvent, config: AppConfig) -> Bool {
        if HotkeyRouter.isPotentialCopy(event: event, config: config) {
            DispatchQueue.main.async { [weak self] in
                self?.onPotentialCopy?()
            }
        }

        guard let matched = HotkeyRouter.match(
            event: event,
            config: config,
            hardwareHandledKeyCodes: functionKeyMapper.hardwareHandledKeyCodes
        ) else {
            return false
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch matched {
        case .launcher:
            if !isRepeat {
                DispatchQueue.main.async { [weak self] in self?.onLauncherHotKey?() }
            }
            return true
        case .clipboard:
            if !isRepeat {
                DispatchQueue.main.async { [weak self] in self?.onClipboardHotKey?() }
            }
            return true
        case .rule(let rule):
            if isRepeat && !HotkeyRouter.allowsKeyRepeat(for: rule.action) {
                return true
            }
            let action = rule.action
            DispatchQueue.main.async { [weak self] in
                self?.actions.perform(action)
            }
            return true
        }
    }

    private func updateFrontmostApp(_ bundleID: String?) {
        let isGecko = ScrollProcessor.isGeckoBundleID(bundleID)
        lock.lock()
        frontmostBundleID = bundleID
        frontmostIsGecko = isGecko
        lock.unlock()
    }
}
