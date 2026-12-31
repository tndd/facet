import AppKit
import ApplicationServices
import FacetCore

/// Immutable reference snapshot of only input-relevant config fields so hot-path CGEvent callbacks
/// incur a single ARC retain instead of deep-copying the entire `AppConfig` struct on every event.
private final class InputConfigSnapshot {
    let windowControl: WindowControlConfig
    let eikana: EikanaConfig
    let scroll: ScrollConfig
    let launcher: LauncherConfig
    let keyBindings: [KeyBindingRule]

    init(_ config: AppConfig) {
        self.windowControl = config.windowControl
        self.eikana = config.eikana
        self.scroll = config.scroll
        self.launcher = config.launcher
        self.keyBindings = config.keyBindings
    }
}

/// Unified CGEventTap handling (taps that are not needed at the moment stay disabled):
/// 1. Hover-based Ctrl window move & Alt window resize (`HoverWindowDragController`)
/// 2. ⌘英かな (Left/Right Command single tap -> EISUU/KANA via `EikanaStateMachine`)
/// 3. Custom F-key & Launcher/Clipboard hotkeys (`HotkeyRouter`)
/// 4. External Mouse Scroll & Horizontal Spaces (`ScrollEventHandler`)
final class InputEngine {
    private let lock = NSLock()
    private var config: AppConfig
    private var inputSnapshot: InputConfigSnapshot
    private let actions: SystemActions
    private let hoverDrag = HoverWindowDragController()
    private let eikana = EikanaStateMachine()
    private let scrollHandler = ScrollEventHandler()
    let functionKeyMapper: FunctionKeyMapper
    /// 回帰テスト用の差し替え。通常はタップと権限の状態で判断する。
    private let canRemapOverride: (() -> Bool)?
    var onLauncherHotKey: (() -> Void)?
    var onClipboardHotKey: (() -> Void)?
    var onPotentialCopy: (() -> Void)?

    private var suspended = false
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var mouseMoveTap: CFMachPort?
    private var mouseMoveRunLoopSource: CFRunLoopSource?
    private var mouseMoveTapEnabled = false
    private var dragTap: CFMachPort?
    private var dragRunLoopSource: CFRunLoopSource?
    private var dragTapEnabled = false
    /// トラックパッドだけの間は全スクロールで起こされないよう、外付けマウスの接続中だけ有効にする。
    private var scrollTap: CFMachPort?
    private var scrollRunLoopSource: CFRunLoopSource?
    private var scrollTapEnabled = false
    private let mouseMonitor = ExternalMouseMonitor()
    private var commandHeld = false
    private var swallowedKeyCodes: Set<UInt16> = []
    private var bypassForDrawer = false
    private var captureHandler: ((UInt16) -> Void)?
    private var frontmostBundleID: String?
    private var frontmostIsGecko = false
    private var appActivationObserver: NSObjectProtocol?

    var isTapActive: Bool {
        eventTap.map { CFMachPortIsValid($0) } ?? false
    }

    init(config: AppConfig, actions: SystemActions,
         functionKeyMapper: FunctionKeyMapper = FunctionKeyMapper(), canRemap: (() -> Bool)? = nil) {
        self.functionKeyMapper = functionKeyMapper
        self.canRemapOverride = canRemap
        self.config = config
        self.inputSnapshot = InputConfigSnapshot(config)
        self.actions = actions
    }

    deinit {
        stop()
    }

    func update(config: AppConfig) {
        let snapshot = InputConfigSnapshot(config)
        lock.lock()
        self.config = config
        self.inputSnapshot = snapshot
        lock.unlock()
        syncKeyMapping()
        let wantsMouseMoved = config.windowControl.moveEnabled || config.windowControl.resizeEnabled
        if !wantsMouseMoved {
            setMouseMoveTapEnabled(false)
            setDragTapEnabled(false)
        }
    }

    func setBypassForDrawer(_ bypassing: Bool) {
        lock.lock()
        bypassForDrawer = bypassing
        lock.unlock()
        if bypassing {
            setMouseMoveTapEnabled(false)
            setDragTapEnabled(false)
            if Thread.isMainThread {
                eikana.cancelCurrentTap()
                hoverDrag.reset()
                swallowedKeyCodes.removeAll()
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.eikana.cancelCurrentTap()
                    self?.hoverDrag.reset()
                    self?.swallowedKeyCodes.removeAll()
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
        guard AXIsProcessTrusted() else {
            deactivate()
            return false
        }
        if let tap = eventTap, CFMachPortIsValid(tap) {
            syncKeyMapping()
            return true
        }
        if eventTap != nil {
            tearDownTapsOnly()
        }

        // Keep mouseMoved, leftMouseDragged and scrollWheel OUT of the primary defaultTap mask so normal
        // 120Hz+ cursor motion, app drags (text selection, scrollbars, file drags) and trackpad scrolls never wake Facet.
        var mask: CGEventMask = 0
        mask |= (1 << CGEventType.flagsChanged.rawValue)
        mask |= (1 << CGEventType.keyDown.rawValue)
        mask |= (1 << CGEventType.keyUp.rawValue)
        mask |= (1 << CGEventType.leftMouseDown.rawValue)
        mask |= (1 << CGEventType.leftMouseUp.rawValue)
        mask |= (1 << CGEventType.rightMouseDown.rawValue)
        mask |= (1 << CGEventType.otherMouseDown.rawValue)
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

        guard let tap else {
            functionKeyMapper.clear()
            return false
        }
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
            lock.lock()
            mouseMoveTap = moveTap
            mouseMoveTapEnabled = false
            lock.unlock()
            let moveSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, moveTap, 0)
            mouseMoveRunLoopSource = moveSource
            if let moveSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), moveSource, .commonModes)
            }
            CGEvent.tapEnable(tap: moveTap, enable: false)
        }

        // Prepare disabled defaultTap for leftMouseDragged, enabled ONLY during an active Ctrl/Opt click-drag.
        let dragMask: CGEventMask = (1 << CGEventType.leftMouseDragged.rawValue)
        let dragCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<InputEngine>.fromOpaque(userInfo).takeUnretainedValue()
            return engine.handleLeftDragEvent(type: type, event: event)
        }
        if let dTap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: dragMask, callback: dragCallback, userInfo: context
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: dragMask, callback: dragCallback, userInfo: context
        ) {
            lock.lock()
            dragTap = dTap
            dragTapEnabled = false
            lock.unlock()
            let dSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, dTap, 0)
            dragRunLoopSource = dSource
            if let dSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), dSource, .commonModes)
            }
            CGEvent.tapEnable(tap: dTap, enable: false)
        }

        let scrollCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<InputEngine>.fromOpaque(userInfo).takeUnretainedValue()
            return engine.handleScrollEvent(type: type, event: event)
        }
        let scrollMask: CGEventMask = (1 << CGEventType.scrollWheel.rawValue)
        if let sTap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: scrollMask, callback: scrollCallback, userInfo: context
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: scrollMask, callback: scrollCallback, userInfo: context
        ) {
            lock.lock()
            scrollTap = sTap
            scrollTapEnabled = false
            lock.unlock()
            let sSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, sTap, 0)
            scrollRunLoopSource = sSource
            if let sSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), sSource, .commonModes)
            }
            CGEvent.tapEnable(tap: sTap, enable: false)
        }
        mouseMonitor.onChange = { [weak self] _ in self?.refreshScrollTap() }
        mouseMonitor.start()
        refreshScrollTap()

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
        syncKeyMapping()
        return true
    }

    /// 割り当てた操作を実行するのはイベントタップなので、タップが使えない間はキーを置き換えない。
    private func syncKeyMapping(force: Bool = false) {
        lock.lock()
        let currentConfig = config
        lock.unlock()
        if canRemapOverride?() ?? (isTapActive && AXIsProcessTrusted()) {
            functionKeyMapper.apply(config: currentConfig, force: force)
        } else {
            functionKeyMapper.clear()
        }
    }

    func suspendTaps() {
        lock.lock()
        suspended = true
        lock.unlock()
        setMouseMoveTapEnabled(false)
        setDragTapEnabled(false)
        commandHeld = false
        refreshScrollTap()
        if let tap = eventTap, CFMachPortIsValid(tap) { CGEvent.tapEnable(tap: tap, enable: false) }
        eikana.cancelCurrentTap()
        hoverDrag.reset()
        swallowedKeyCodes.removeAll()
    }

    func resumeTaps() {
        lock.lock()
        suspended = false
        let currentConfig = config
        lock.unlock()
        if let tap = eventTap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            refreshScrollTap()
        } else {
            _ = start()
        }
        // Re-apply HID top-row mappings on wake in case macOS/Bluetooth reset UserKeyMapping.
        if currentConfig.remapTopRowWithoutFn {
            syncKeyMapping(force: true)
        }
    }

    private func tearDownTapsOnly() {
        lock.lock()
        let moveTap = mouseMoveTap
        mouseMoveTap = nil
        mouseMoveTapEnabled = false
        let dTap = dragTap
        dragTap = nil
        dragTapEnabled = false
        let sTap = scrollTap
        scrollTap = nil
        scrollTapEnabled = false
        let tap = eventTap
        eventTap = nil
        lock.unlock()

        if let moveTap {
            CGEvent.tapEnable(tap: moveTap, enable: false)
            CFMachPortInvalidate(moveTap)
        }
        if let moveSource = mouseMoveRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), moveSource, .commonModes)
            mouseMoveRunLoopSource = nil
        }
        if let dTap {
            CGEvent.tapEnable(tap: dTap, enable: false)
            CFMachPortInvalidate(dTap)
        }
        if let dSource = dragRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), dSource, .commonModes)
            dragRunLoopSource = nil
        }
        if let sTap {
            CGEvent.tapEnable(tap: sTap, enable: false)
            CFMachPortInvalidate(sTap)
        }
        if let sSource = scrollRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), sSource, .commonModes)
            scrollRunLoopSource = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
    }

    func stop() {
        releaseInput()
        functionKeyMapper.resetSync()
    }

    /// 実行中に権限を失ったとき用。終了時と違い、割当の解除を待たない。
    func deactivate() {
        releaseInput()
        commandHeld = false
        functionKeyMapper.clear()
    }

    private func releaseInput() {
        tearDownTapsOnly()
        mouseMonitor.stop()
        if let obs = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivationObserver = nil
        }
        hoverDrag.reset()
        eikana.cancelCurrentTap()
        swallowedKeyCodes.removeAll()
    }

    private func setMouseMoveTapEnabled(_ enable: Bool) {
        lock.lock()
        guard let moveTap = mouseMoveTap, CFMachPortIsValid(moveTap), mouseMoveTapEnabled != enable else {
            lock.unlock()
            return
        }
        mouseMoveTapEnabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: moveTap, enable: enable)
    }

    private func setDragTapEnabled(_ enable: Bool) {
        lock.lock()
        guard let dTap = dragTap, CFMachPortIsValid(dTap), dragTapEnabled != enable else {
            lock.unlock()
            return
        }
        dragTapEnabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: dTap, enable: enable)
    }

    /// Command 押下中は、スクロールを英数／かなの単押し取り消しに使うため、マウスがなくても受け取る。
    private func refreshScrollTap() {
        lock.lock()
        let enable = !suspended && (mouseMonitor.isConnected || (commandHeld && inputSnapshot.eikana.enabled))
        guard let sTap = scrollTap, CFMachPortIsValid(sTap), scrollTapEnabled != enable else {
            lock.unlock()
            return
        }
        scrollTapEnabled = enable
        lock.unlock()
        CGEvent.tapEnable(tap: sTap, enable: enable)
    }

    private func handleScrollEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        let passThrough = suspended || bypassForDrawer
        let snap = inputSnapshot
        let isGecko = frontmostIsGecko
        let sTap = scrollTap
        let expectedEnabled = scrollTapEnabled
        lock.unlock()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let sTap, expectedEnabled { CGEvent.tapEnable(tap: sTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel, !passThrough,
              event.getIntegerValueField(.eventSourceUserData) != SystemActions.syntheticEventTag else {
            return Unmanaged.passUnretained(event)
        }
        eikana.cancelCurrentTap()
        return scrollHandler.handle(
            event: event,
            config: snap.scroll,
            now: { ProcessInfo.processInfo.systemUptime },
            targetIsGecko: isGecko
        ) { [weak self] action in
            DispatchQueue.main.async { self?.actions.perform(action) }
        }
    }

    private func handleMouseMovedEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        let isSuspended = suspended
        let bypassing = bypassForDrawer
        let snap = inputSnapshot
        let moveTap = mouseMoveTap
        let expectedEnabled = mouseMoveTapEnabled
        lock.unlock()

        if isSuspended { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let moveTap, expectedEnabled {
                CGEvent.tapEnable(tap: moveTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .mouseMoved else { return Unmanaged.passUnretained(event) }

        if bypassing {
            setMouseMoveTapEnabled(false)
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if hoverDrag.handleMouseMoved(cursor: event.location, flags: event.flags, config: snap.windowControl, now: now) {
            eikana.cancelCurrentTap()
        }
        if hoverDrag.isIdle {
            setMouseMoveTapEnabled(false)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleLeftDragEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        let isSuspended = suspended
        let bypassing = bypassForDrawer
        let dTap = dragTap
        let expectedEnabled = dragTapEnabled
        lock.unlock()

        if isSuspended || bypassing {
            setDragTapEnabled(false)
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let dTap, expectedEnabled {
                CGEvent.tapEnable(tap: dTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .leftMouseDragged else { return Unmanaged.passUnretained(event) }

        if hoverDrag.handleLeftMouseDragged(to: event.location, now: ProcessInfo.processInfo.systemUptime) {
            return nil
        }
        setDragTapEnabled(false)
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Unified Event Dispatch (Runs on Main RunLoop)

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if event.getIntegerValueField(.eventSourceUserData) == SystemActions.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let isSuspended = suspended
        let bypassing = bypassForDrawer
        let snap = inputSnapshot
        let capture = captureHandler
        let frontBundle = frontmostBundleID
        let tap = eventTap
        lock.unlock()

        if isSuspended { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if bypassing {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, let capture {
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            lock.lock()
            captureHandler = nil
            lock.unlock()
            DispatchQueue.main.async { capture(code) }
            return nil
        }

        switch type {
        case .flagsChanged:
            commandHeld = event.flags.contains(.maskCommand)
            refreshScrollTap()
            let now = ProcessInfo.processInfo.systemUptime
            handleFlagsChanged(event: event, config: snap.eikana, frontmostBundleID: frontBundle, now: now)
            hoverDrag.updateIntent(for: event.flags, config: snap.windowControl)
            setMouseMoveTapEnabled(!hoverDrag.isIdle)
            if !hoverDrag.isDragging {
                setDragTapEnabled(false)
            }
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            return Unmanaged.passUnretained(event)

        case .keyDown:
            eikana.cancelCurrentTap()
            hoverDrag.suppressForKeyPress()
            setMouseMoveTapEnabled(false)
            setDragTapEnabled(false)
            if handleKeyDown(event: event, snap: snap) {
                let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                swallowedKeyCodes.insert(code)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            // O(1) lock-free fast path: only swallow keyUp if the matching keyDown was swallowed.
            if !swallowedKeyCodes.isEmpty {
                let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if swallowedKeyCodes.remove(code) != nil {
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            eikana.cancelCurrentTap()
            if hoverDrag.handleLeftMouseDown(at: event.location, flags: event.flags, config: snap.windowControl) {
                setDragTapEnabled(true)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            let consumed = hoverDrag.handleLeftMouseUp()
            setDragTapEnabled(false)
            return consumed ? nil : Unmanaged.passUnretained(event)

        case .rightMouseDown, .otherMouseDown:
            eikana.cancelCurrentTap()
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleFlagsChanged(event: CGEvent, config: EikanaConfig, frontmostBundleID: String?, now: TimeInterval) {
        guard config.enabled else { return }
        if !config.excludedBundleIDs.isEmpty,
           let frontmostBundleID,
           config.excludedBundleIDs.contains(frontmostBundleID) {
            eikana.cancelCurrentTap()
            return
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let cmdDown = flags.contains(.maskCommand)
        let others = !flags.intersection([.maskControl, .maskAlternate, .maskShift]).isEmpty
        let maxDur = Double(max(100, config.maxTapDurationMs)) / 1000.0

        if let out = eikana.handleFlagsChanged(
            keyCode: keyCode,
            commandFlagPresent: cmdDown,
            otherModifiersPresent: others,
            now: now,
            maxTapDuration: maxDur,
            swapLeftRight: config.swapLeftRight
        ) {
            let action: CuratedAction = (out == .eisu) ? .eisu : .kana
            DispatchQueue.main.async { [weak self] in
                self?.actions.perform(action)
            }
        }
    }

    private func handleKeyDown(event: CGEvent, snap: InputConfigSnapshot) -> Bool {
        if HotkeyRouter.isPotentialCopy(event: event, launcher: snap.launcher) {
            DispatchQueue.main.async { [weak self] in
                self?.onPotentialCopy?()
            }
        }

        guard let matched = HotkeyRouter.match(
            event: event,
            launcher: snap.launcher,
            keyBindings: snap.keyBindings,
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
