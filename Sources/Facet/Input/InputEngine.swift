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
    private let mainTap = EventTapSlot()
    private let mouseMoveTap = EventTapSlot()
    private let dragTap = EventTapSlot()
    /// トラックパッドだけの間は全スクロールで起こされないよう、外付けマウスの接続中だけ有効にする。
    private let scrollTap = EventTapSlot()
    private let mouseMonitor = ExternalMouseMonitor()
    private var commandHeld = false
    private var swallowedKeyCodes: Set<UInt16> = []
    private var bypassForDrawer = false
    private var captureHandler: ((UInt16) -> Void)?
    private var frontmostBundleID: String?
    private var frontmostIsGecko = false
    private var appActivationObserver: NSObjectProtocol?

    var isTapActive: Bool { mainTap.isInstalled }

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
            mouseMoveTap.setEnabled(false)
            dragTap.setEnabled(false)
        }
    }

    func setBypassForDrawer(_ bypassing: Bool) {
        lock.lock()
        bypassForDrawer = bypassing
        lock.unlock()
        if bypassing {
            mouseMoveTap.setEnabled(false)
            dragTap.setEnabled(false)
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
        if mainTap.isInstalled {
            syncKeyMapping()
            return true
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        // Keep mouseMoved, leftMouseDragged and scrollWheel OUT of the primary defaultTap mask so normal
        // 120Hz+ cursor motion, app drags (text selection, scrollbars, file drags) and trackpad scrolls never wake Facet.
        let installed = mainTap.install(
            events: [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown],
            options: .defaultTap, context: context
        ) { _, type, event, userInfo in
            InputEngine.forward(event, to: userInfo) { $0.handleEvent(type: type, event: event) }
        }
        guard installed else {
            functionKeyMapper.clear()
            return false
        }
        // Listen-only and disabled until a modifier is held, so idle cursor movement costs nothing.
        mouseMoveTap.install(events: [.mouseMoved], options: .listenOnly, context: context) { _, type, event, userInfo in
            InputEngine.forward(event, to: userInfo) { $0.handleMouseMovedEvent(type: type, event: event) }
        }
        // Enabled ONLY during an active Ctrl/Opt click-drag.
        dragTap.install(events: [.leftMouseDragged], options: .defaultTap, context: context) { _, type, event, userInfo in
            InputEngine.forward(event, to: userInfo) { $0.handleLeftDragEvent(type: type, event: event) }
        }
        scrollTap.install(events: [.scrollWheel], options: .defaultTap, context: context) { _, type, event, userInfo in
            InputEngine.forward(event, to: userInfo) { $0.handleScrollEvent(type: type, event: event) }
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

        mainTap.setEnabled(true)
        syncKeyMapping()
        return true
    }

    private static func forward(
        _ event: CGEvent, to userInfo: UnsafeMutableRawPointer?,
        _ handle: (InputEngine) -> Unmanaged<CGEvent>?
    ) -> Unmanaged<CGEvent>? {
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        return handle(Unmanaged<InputEngine>.fromOpaque(userInfo).takeUnretainedValue())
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
        mouseMoveTap.setEnabled(false)
        dragTap.setEnabled(false)
        commandHeld = false
        refreshScrollTap()
        mainTap.setEnabled(false, force: true)
        eikana.cancelCurrentTap()
        hoverDrag.reset()
        swallowedKeyCodes.removeAll()
    }

    func resumeTaps() {
        lock.lock()
        suspended = false
        let currentConfig = config
        lock.unlock()
        if mainTap.isInstalled {
            mainTap.setEnabled(true, force: true)
            refreshScrollTap()
        } else {
            _ = start()
        }
        // Re-apply HID top-row mappings on wake in case macOS/Bluetooth reset UserKeyMapping.
        if currentConfig.remapTopRowWithoutFn {
            syncKeyMapping(force: true)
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
        for tap in [mainTap, mouseMoveTap, dragTap, scrollTap] { tap.remove() }
        mouseMonitor.stop()
        if let obs = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivationObserver = nil
        }
        hoverDrag.reset()
        eikana.cancelCurrentTap()
        swallowedKeyCodes.removeAll()
    }

    /// Command 押下中は、スクロールを英数／かなの単押し取り消しに使うため、マウスがなくても受け取る。
    private func refreshScrollTap() {
        lock.lock()
        let enable = !suspended && (mouseMonitor.isConnected || (commandHeld && inputSnapshot.eikana.enabled))
        lock.unlock()
        scrollTap.setEnabled(enable)
    }

    private func handleScrollEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        let passThrough = suspended || bypassForDrawer
        let snap = inputSnapshot
        let isGecko = frontmostIsGecko
        lock.unlock()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            scrollTap.recoverIfDisabled()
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
        lock.unlock()

        if isSuspended { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            mouseMoveTap.recoverIfDisabled()
            return Unmanaged.passUnretained(event)
        }
        guard type == .mouseMoved else { return Unmanaged.passUnretained(event) }

        if bypassing {
            mouseMoveTap.setEnabled(false)
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if hoverDrag.handleMouseMoved(cursor: event.location, flags: event.flags, config: snap.windowControl, now: now) {
            eikana.cancelCurrentTap()
        }
        if hoverDrag.isIdle {
            mouseMoveTap.setEnabled(false)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleLeftDragEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        let isSuspended = suspended
        let bypassing = bypassForDrawer
        lock.unlock()

        if isSuspended || bypassing {
            dragTap.setEnabled(false)
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            dragTap.recoverIfDisabled()
            return Unmanaged.passUnretained(event)
        }
        guard type == .leftMouseDragged else { return Unmanaged.passUnretained(event) }

        if hoverDrag.handleLeftMouseDragged(to: event.location, now: ProcessInfo.processInfo.systemUptime) {
            return nil
        }
        dragTap.setEnabled(false)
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
        lock.unlock()

        if isSuspended { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            mainTap.recoverIfDisabled()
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
            mouseMoveTap.setEnabled(!hoverDrag.isIdle)
            if !hoverDrag.isDragging {
                dragTap.setEnabled(false)
            }
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            return Unmanaged.passUnretained(event)

        case .keyDown:
            eikana.cancelCurrentTap()
            hoverDrag.suppressForKeyPress()
            mouseMoveTap.setEnabled(false)
            dragTap.setEnabled(false)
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
                dragTap.setEnabled(true)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            let consumed = hoverDrag.handleLeftMouseUp()
            dragTap.setEnabled(false)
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
