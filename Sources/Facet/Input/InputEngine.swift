import AppKit
import ApplicationServices
import FacetCore

/// Single unified CGEventTap handling:
/// 1. Hover-based Ctrl window move & Alt window resize (NO click required!)
/// 2. ⌘英かな (Left/Right Command single tap -> EISUU/KANA)
/// 3. Custom F-key / keyboard bindings (F4 app launch, F6 Light/Dark, F7/F9 backlight, etc.)
/// 4. LinearMouse-style External Mouse Scroll (By Lines default / By Pixels / Multiplier) & Horizontal Scroll -> Spaces
/// 5. Hardware Force Touch pressure events (CGEventType 34) forwarded to ForceTouchMonitor
final class InputEngine {
    private enum HoverIntent: Equatable {
        case none
        case move
        case resize
    }

    private let lock = NSLock()
    private var config: AppConfig
    private let actions: SystemActions
    private let windowController = WindowController()
    private let eikana = EikanaStateMachine()
    private let scrollProcessor = ScrollProcessor()
    let functionKeyMapper = FunctionKeyMapper()
    weak var forceTouchMonitor: ForceTouchMonitor?
    var onLauncherHotKey: (() -> Void)?
    var onClipboardHotKey: (() -> Void)?
    var onPotentialCopy: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapCapturesMouseMoved = false
    private var bypassForDrawer = false
    private var captureHandler: ((UInt16) -> Void)?
    private var frontmostBundleID: String?
    private var frontmostIsGecko = false
    private var appActivationObserver: NSObjectProtocol?

    // Hover move/resize state (modifier + mouse move without clicking)
    private var currentHoverIntent: HoverIntent = .none
    private var hoverStartCursor: CGPoint?
    private var hoverSuppressedByKey = false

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
        if eventTap != nil && wantsMouseMoved != tapCapturesMouseMoved {
            stop()
            _ = start()
        }
    }

    func setBypassForDrawer(_ bypassing: Bool) {
        lock.lock()
        bypassForDrawer = bypassing
        if bypassing {
            eikana.cancelCurrentTap()
            windowController.endDrag()
            currentHoverIntent = .none
            hoverStartCursor = nil
        }
        lock.unlock()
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

        let wantsMouseMoved = currentConfig.windowControl.moveEnabled || currentConfig.windowControl.resizeEnabled
        var mask: CGEventMask = 0
        mask |= (1 << CGEventType.flagsChanged.rawValue)
        mask |= (1 << CGEventType.keyDown.rawValue)
        mask |= (1 << CGEventType.keyUp.rawValue)
        if wantsMouseMoved {
            mask |= (1 << CGEventType.mouseMoved.rawValue)
        }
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
        tapCapturesMouseMoved = wantsMouseMoved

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
        windowController.endDrag()
        currentHoverIntent = .none
        hoverStartCursor = nil
        functionKeyMapper.resetSync()
    }

    // MARK: - Unified Event Dispatch
    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == SystemActions.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        // Zero-allocation fast-path for 120Hz mouse moves when no modifier is held and no drag is active.
        if type == .mouseMoved {
            let activeMods = event.flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
            if activeMods.isEmpty && currentHoverIntent == .none && !windowController.isActive {
                return Unmanaged.passUnretained(event)
            }
        }

        lock.lock()
        let bypassing = bypassForDrawer
        let cfg = config
        let capture = captureHandler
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
                let consumed = monitor.handlePressureEvent(stage: nsEvent.stage, pressure: Double(nsEvent.pressure))
                if consumed { return nil }
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event: event, config: cfg, now: now)
            updateHoverIntentForFlags(event.flags, config: cfg)
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            handleHoverMove(cursor: event.location, flags: event.flags, config: cfg, now: now)
            return Unmanaged.passUnretained(event)

        case .keyDown:
            eikana.cancelCurrentTap()
            // Pressing a key while holding Ctrl/Opt means a keyboard shortcut (e.g. Ctrl+C) — suppress hover drag!
            hoverSuppressedByKey = true
            if windowController.isActive {
                windowController.endDrag()
            }
            if handleKeyDown(event: event, config: cfg) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            if shouldConsumeKeyUp(event: event, config: cfg) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            eikana.cancelCurrentTap()
            // Also keep click-drag compatibility if user clicks while holding modifier
            if handleLeftMouseDown(event: event, config: cfg) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDragged:
            if windowController.isActive {
                windowController.updateDrag(to: event.location, now: now)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            if windowController.isActive && currentHoverIntent == .none {
                windowController.endDrag()
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseDown, .otherMouseDown:
            eikana.cancelCurrentTap()
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            eikana.cancelCurrentTap()
            return handleScrollWheel(event: event, config: cfg, now: now)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - 1. Hover Window Move / Resize (No Click Needed!)
    private func desiredHoverIntent(flags: CGEventFlags, config: AppConfig) -> HoverIntent {
        let wc = config.windowControl
        if wc.moveEnabled && modifierMatches(wc.moveModifier, flags: flags) { return .move }
        if wc.resizeEnabled && modifierMatches(wc.resizeModifier, flags: flags) { return .resize }
        return .none
    }

    private func updateHoverIntentForFlags(_ flags: CGEventFlags, config: AppConfig) {
        let intent = desiredHoverIntent(flags: flags, config: config)
        if intent == .none {
            hoverSuppressedByKey = false
            hoverStartCursor = nil
            currentHoverIntent = .none
            if windowController.isActive {
                windowController.endDrag()
            }
        } else if intent != currentHoverIntent {
            // Modifier pressed or switched (e.g., Ctrl -> Option)
            hoverSuppressedByKey = false
            hoverStartCursor = nil
            currentHoverIntent = intent
            if windowController.isActive {
                windowController.endDrag()
            }
        }
    }

    private func handleHoverMove(cursor: CGPoint, flags: CGEventFlags, config: AppConfig, now: TimeInterval) {
        let intent = desiredHoverIntent(flags: flags, config: config)
        if intent == .none {
            if currentHoverIntent != .none || windowController.isActive {
                currentHoverIntent = .none
                hoverStartCursor = nil
                windowController.endDrag()
            }
            return
        }

        guard !hoverSuppressedByKey else { return }

        if intent != currentHoverIntent {
            currentHoverIntent = intent
            hoverStartCursor = cursor
            windowController.endDrag()
            return
        }

        if windowController.isActive {
            windowController.updateDrag(to: cursor, now: now)
            return
        }

        // Small 2pt dead-zone prevents accidental twitch when tapping Ctrl/Opt for shortcuts
        guard let start = hoverStartCursor else {
            hoverStartCursor = cursor
            return
        }
        let dist = hypot(cursor.x - start.x, cursor.y - start.y)
        guard dist >= 2.0 else { return }

        eikana.cancelCurrentTap()
        _ = windowController.beginDrag(
            at: start,
            isResize: (intent == .resize),
            excludedBundleIDs: config.windowControl.excludedBundleIDs
        )
        if windowController.isActive {
            windowController.updateDrag(to: cursor, now: now)
        }
    }

    // MARK: - 2. ⌘英かな
    private func handleFlagsChanged(event: CGEvent, config: AppConfig, now: TimeInterval) {
        guard config.eikana.enabled else { return }
        if !config.eikana.excludedBundleIDs.isEmpty {
            lock.lock()
            let front = frontmostBundleID
            lock.unlock()
            if let front, config.eikana.excludedBundleIDs.contains(front) {
                eikana.cancelCurrentTap()
                return
            }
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

    // MARK: - 3. Key Bindings (F4 / F6 / F7 / F9 / Custom)
    private func matchingRule(for event: CGEvent, config: AppConfig) -> KeyBindingRule? {
        let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        guard mods.isEmpty else { return nil }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if functionKeyMapper.hardwareHandledKeyCodes.contains(code) { return nil }
        return config.keyBindings.first { $0.enabled && $0.keyCode == code }
    }

    private func handleKeyDown(event: CGEvent, config: AppConfig) -> Bool {
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])

        // Observe Cmd+C / Cmd+X non-destructively to wake ClipboardMonitor immediately (zero polling cost)
        if config.launcher.clipboardEnabled && mods == .maskCommand && (code == 8 || code == 7) {
            DispatchQueue.main.async { [weak self] in
                self?.onPotentialCopy?()
            }
        }

        // Launcher & Clipboard global hotkeys inside the unified CGEventTap (zero extra daemon/tap)
        if config.launcher.enabled {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if matchesLauncherHotkey(code: code, mods: mods, hotkey: config.launcher.hotkey) {
                if !isRepeat {
                    DispatchQueue.main.async { [weak self] in
                        self?.onLauncherHotKey?()
                    }
                }
                return true
            }
            if config.launcher.clipboardEnabled,
               matchesClipboardHotkey(code: code, mods: mods, hotkey: config.launcher.clipboardHotkey) {
                if !isRepeat {
                    DispatchQueue.main.async { [weak self] in
                        self?.onClipboardHotKey?()
                    }
                }
                return true
            }
        }

        guard let rule = matchingRule(for: event, config: config) else { return false }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if isRepeat {
            switch rule.action {
            case .keyboardBacklightDown, .keyboardBacklightUp, .displayBrightnessDown, .displayBrightnessUp, .volumeDown, .volumeUp:
                break
            default:
                return true
            }
        }
        let action = rule.action
        DispatchQueue.main.async { [weak self] in
            self?.actions.perform(action)
        }
        return true
    }

    private func shouldConsumeKeyUp(event: CGEvent, config: AppConfig) -> Bool {
        if config.launcher.enabled {
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            if matchesLauncherHotkey(code: code, mods: mods, hotkey: config.launcher.hotkey) {
                return true
            }
            if config.launcher.clipboardEnabled,
               matchesClipboardHotkey(code: code, mods: mods, hotkey: config.launcher.clipboardHotkey) {
                return true
            }
        }
        return matchingRule(for: event, config: config) != nil
    }

    private func matchesLauncherHotkey(code: UInt16, mods: CGEventFlags, hotkey: LauncherHotkey) -> Bool {
        guard code == hotkey.keyCode else { return false }
        switch hotkey {
        case .optionSpace:  return mods == .maskAlternate
        case .commandSpace: return mods == .maskCommand
        case .controlSpace: return mods == .maskControl
        }
    }

    private func matchesClipboardHotkey(code: UInt16, mods: CGEventFlags, hotkey: ClipboardHotkey) -> Bool {
        guard code == hotkey.keyCode else { return false }
        switch hotkey {
        case .optionShiftV:  return mods == [.maskAlternate, .maskShift]
        case .commandShiftV: return mods == [.maskCommand, .maskShift]
        case .disabled:      return false
        }
    }

    private func modifierMatches(_ key: ModifierKey, flags: CGEventFlags) -> Bool {
        let active = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        switch key {
        case .control: return active == .maskControl
        case .option:  return active == .maskAlternate
        case .command: return active == .maskCommand
        case .shift:   return active == .maskShift
        }
    }

    private func handleLeftMouseDown(event: CGEvent, config: AppConfig) -> Bool {
        let intent = desiredHoverIntent(flags: event.flags, config: config)
        guard intent != .none else { return false }
        if windowController.isActive { return true }
        return windowController.beginDrag(
            at: event.location,
            isResize: (intent == .resize),
            excludedBundleIDs: config.windowControl.excludedBundleIDs
        )
    }

    private func updateFrontmostApp(_ bundleID: String?) {
        let isGecko = ScrollProcessor.isGeckoBundleID(bundleID)
        lock.lock()
        frontmostBundleID = bundleID
        frontmostIsGecko = isGecko
        lock.unlock()
    }

    // MARK: - 4. LinearMouse Scroll Modes (By Lines / By Pixels / Multiplier) & Horizontal Spaces
    private func handleScrollWheel(event: CGEvent, config: AppConfig, now: TimeInterval) -> Unmanaged<CGEvent>? {
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        // LinearMouse method: Trackpad/Magic Mouse gesture scrolls ALWAYS carry non-zero scrollPhase or momentumPhase.
        // External mice (including smooth/continuous thumb wheels like Logitech MX Master) carry phase == 0 & momentum == 0!
        let isTrackpad = (scrollPhase != 0 || momentumPhase != 0)

        lock.lock()
        let isGecko = frontmostIsGecko
        lock.unlock()

        let intY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let deltaY = intY != 0 ? intY : (fixedY != 0 ? fixedY : pointY)

        let intX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let fixedX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointX = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let deltaX = intX != 0 ? intX : (fixedX != 0 ? fixedX : pointX)

        let result = scrollProcessor.process(
            isContinuousTrackpad: isTrackpad,
            deltaY: deltaY,
            deltaX: deltaX,
            now: now,
            config: config.scroll,
            targetIsGecko: isGecko
        )

        switch result.trigger {
        case .switchSpaceLeft:
            DispatchQueue.main.async { [weak self] in self?.actions.perform(.switchSpaceLeft) }
        case .switchSpaceRight:
            DispatchQueue.main.async { [weak self] in self?.actions.perform(.switchSpaceRight) }
        case .none:
            break
        }

        if result.consumeEvent { return nil }

        if !isTrackpad {
            switch result.unitMode {
            case .byLines:
                // Discrete line-unit scroll (LinearMouse "By lines" default)
                let linesY = Int64(result.verticalDelta.rounded())
                let linesX = Int64(result.horizontalDelta.rounded())
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: linesY)
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: linesX)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(linesY) * 10.0)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(linesX) * 10.0)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(linesY))
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(linesX))

            case .byPixels:
                // Continuous pixel-unit scroll (LinearMouse "By pixels")
                let pxY = result.verticalDelta
                let pxX = result.horizontalDelta
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((pxY / 10.0).rounded()))
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((pxX / 10.0).rounded()))
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: pxY)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: pxX)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: pxY / 10.0)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: pxX / 10.0)

            case .multiplier:
                // Scale OS-native deltas by multiplier
                let scaledY = Int64(result.verticalDelta.rounded())
                let scaledX = Int64(result.horizontalDelta.rounded())
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: scaledY)
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: scaledX)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: result.verticalDelta * 10.0)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: result.horizontalDelta * 10.0)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: result.verticalDelta)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: result.horizontalDelta)
            }
        }
        return Unmanaged.passUnretained(event)
    }
}
