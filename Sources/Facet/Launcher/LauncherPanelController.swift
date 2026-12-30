import AppKit
import QuartzCore
import SwiftUI
import FacetCore

/// Borderless floating NSPanel that can accept key focus cleanly (including full Japanese IME support).
private final class LauncherPanel: NSPanel {
    var onOpenSettingsShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers
        if mods == .command && (event.keyCode == 43 || chars == ",") {
            onOpenSettingsShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Manages the lifecycle, positioning, focus restoration, and IME-safe keyboard handling of the floating launcher.
/// Lazily constructs the panel on first open and holds zero timers/animations when hidden.
@MainActor
final class LauncherPanelController: NSObject, NSWindowDelegate {
    let viewModel: LauncherViewModel
    private let actions: SystemActions
    private let getConfig: () -> LauncherConfig
    private let onOpenFacetSettings: () -> Void
    private let onSaveQuickNote: (String, NoteColor) -> Bool
    private let onOpenNotesBoard: () -> Void

    private let inputSourceSwitcher = InputSourceSwitcher()
    private let toast = LauncherToast()
    private var keyHandler: LauncherKeyHandler!
    private var panel: LauncherPanel?
    private var hostingController: NSHostingController<LauncherView>?
    private var previousApp: NSRunningApplication?
    private var anchorCenterX: CGFloat?
    private var anchorTopY: CGFloat?
    private var anchorMinY: CGFloat = 40
    private var anchorScreenFrame: NSRect = .zero
    private var isRepositioning = false
    private var isAnimatingMorph = false
    private var morphGeneration: UInt64 = 0
    private var morphTimer: Timer?

    deinit {
        morphTimer?.invalidate()
    }

    var isVisible: Bool { panel?.isVisible == true }

    init(
        viewModel: LauncherViewModel,
        actions: SystemActions,
        getConfig: @escaping () -> LauncherConfig,
        onOpenFacetSettings: @escaping () -> Void,
        onSaveQuickNote: @escaping (String, NoteColor) -> Bool = { _, _ in false },
        onOpenNotesBoard: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.actions = actions
        self.getConfig = getConfig
        self.onOpenFacetSettings = onOpenFacetSettings
        self.onSaveQuickNote = onSaveQuickNote
        self.onOpenNotesBoard = onOpenNotesBoard
        super.init()

        self.keyHandler = LauncherKeyHandler(
            viewModel: viewModel,
            onHide: { [weak self] in self?.hide(restoreFocus: true) },
            onSaveQuickNote: onSaveQuickNote
        )

        viewModel.onRequestExecute = { [weak self] item, alternate in
            self?.execute(item, alternate: alternate)
        }
        viewModel.onRequestHide = { [weak self] in
            self?.hide(restoreFocus: true)
        }
        viewModel.onModeChanged = { [weak self] oldMode, newMode in
            self?.handleModeChanged(from: oldMode, to: newMode)
        }
        viewModel.terminalSession.onFullscreenStateChanged = { [weak self] _ in
            self?.restoreInputFocusAfterModeChange()
        }
        viewModel.onDidCopyClipboardEntry = { [weak self] _ in
            self?.toast.show(message: "クリップボードにコピーしました")
        }
    }

    func toggle(mode: LauncherSearchMode = .all) {
        if isVisible {
            if viewModel.effectiveMode != mode && mode != .all {
                viewModel.activeTab = mode
                return
            }
            hide(restoreFocus: true)
        } else {
            show(mode: mode)
        }
    }

    func show(mode: LauncherSearchMode = .all) {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }

        let panel = ensurePanel()
        stopMorphAnimation()

        captureAnchorForCurrentScreen()
        if mode == .terminal {
            let target = clampedTerminalSize(for: panel)
            viewModel.morphWidth = target.width
            viewModel.morphHeight = target.height
        } else {
            viewModel.morphWidth = nil
            viewModel.morphHeight = nil
        }

        viewModel.prepareForOpen(initialMode: mode)
        positionPanel(panel, forceLayout: true)
        keyHandler.install(for: panel)

        let forceASCII = getConfig().forceAsciiInputSource
        if forceASCII {
            inputSourceSwitcher.switchToASCIIAndRememberCurrent()
        }

        // Use makeKeyAndOrderFront WITHOUT NSApp.activate(ignoringOtherApps: true)
        // so Facet's Settings window never jumps to the front behind the launcher!
        panel.makeKeyAndOrderFront(nil)

        // Ensure SwiftUI's TextField receives first responder & top-edge stays pinned after initial render
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if !self.isAnimatingMorph {
                self.positionPanel(panel, forceLayout: true)
            }
            panel.makeKeyAndOrderFront(nil)
            if forceASCII {
                self.inputSourceSwitcher.switchToASCIIAndRememberCurrent()
            }
            if let textField = Self.findFirstTextField(in: panel.contentView) {
                panel.makeFirstResponder(textField)
            }
        }
    }

    func hide(restoreFocus: Bool) {
        stopMorphAnimation()
        keyHandler.remove()
        viewModel.morphWidth = nil
        viewModel.morphHeight = nil
        viewModel.cleanupOnClose()
        inputSourceSwitcher.restorePreviousIfNeeded()
        panel?.orderOut(nil)
        anchorCenterX = nil
        anchorTopY = nil
        anchorScreenFrame = .zero

        if restoreFocus, let prev = previousApp, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate()
        }
        previousApp = nil
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        if isVisible {
            // Do not fight the user's click onto another app; simply hide cleanly without stealing focus back
            hide(restoreFocus: false)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard isVisible, !isRepositioning, let panel else { return }
        reanchorTopEdge(of: panel)
    }

    // MARK: - Panel Construction & Positioning

    private func ensurePanel() -> LauncherPanel {
        if let existing = panel { return existing }

        let hosting = NSHostingController(rootView: LauncherView(vm: viewModel))
        hosting.sizingOptions = [.preferredContentSize]
        self.hostingController = hosting

        let metrics = currentMetrics()
        let created = LauncherPanel(
            contentRect: NSRect(x: 0, y: 0, width: metrics.panelWidth, height: metrics.initialPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.becomesKeyOnlyIfNeeded = false
        created.contentViewController = hosting
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        created.isMovableByWindowBackground = false
        created.hidesOnDeactivate = false
        created.delegate = self
        created.onOpenSettingsShortcut = { [weak self] in
            guard let self else { return }
            self.openSettingsFromLauncher()
        }

        panel = created
        return created
    }

    private func currentMetrics() -> LauncherLayoutMetrics {
        LauncherLayoutMetrics(
            windowScale: viewModel.windowScale,
            widthScale: viewModel.widthScale,
            terminalWidth: viewModel.terminalWidth,
            terminalHeight: viewModel.terminalHeight
        )
    }

    private func openSettingsFromLauncher() {
        previousApp = nil
        hide(restoreFocus: false)
        DispatchQueue.main.async { [weak self] in
            self?.onOpenFacetSettings()
        }
    }

    private func captureAnchorForCurrentScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        anchorScreenFrame = visible
        anchorCenterX = visible.midX
        anchorTopY = visible.maxY - min(180, visible.height * 0.18)
        anchorMinY = visible.minY + 40
    }

    private func frameForMode(
        _ mode: LauncherSearchMode,
        in panel: NSPanel,
        measureContent: Bool,
        anchorMidX overrideMidX: CGFloat? = nil,
        anchorMaxY overrideMaxY: CGFloat? = nil
    ) -> NSRect {
        if anchorCenterX == nil || anchorTopY == nil {
            captureAnchorForCurrentScreen()
        }
        let visible = anchorScreenFrame.isEmpty
            ? (panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
            : anchorScreenFrame
        let centerX = overrideMidX ?? anchorCenterX ?? visible.midX
        let topY = overrideMaxY ?? anchorTopY ?? (visible.maxY - min(180, visible.height * 0.18))

        let metrics = currentMetrics()
        let width: CGFloat
        let height: CGFloat

        if mode == .terminal {
            width = min(metrics.terminalPanelWidth, max(480, visible.width - 32))
            height = min(metrics.terminalPanelHeight, max(280, visible.height - 48))
        } else {
            let fallbackWidth = metrics.panelWidth
            let fallbackHeight = metrics.fallbackPanelHeight(
                mode: mode,
                resultCount: viewModel.results.count,
                maxVisibleResults: viewModel.maxVisibleResults
            )
            if measureContent {
                let measured = panel.contentView?.fittingSize ?? .zero
                width = measured.width > 100 ? round(measured.width) : fallbackWidth
                height = measured.height > 30 ? round(measured.height) : fallbackHeight
            } else {
                width = fallbackWidth
                height = fallbackHeight
            }
        }

        let rawX = round(centerX - width / 2.0)
        let minX = visible.minX + 16
        let maxX = max(minX, visible.maxX - width - 16)
        let clampedX = min(max(rawX, minX), maxX)

        let rawY = round(topY - height)
        let minAllowedY = visible.minY + 24
        let maxAllowedY = max(minAllowedY, visible.maxY - height - 16)
        let clampedY = min(max(rawY, minAllowedY), maxAllowedY)
        return NSRect(x: clampedX, y: clampedY, width: width, height: height)
    }

    private func positionPanel(_ panel: NSPanel, forceLayout: Bool) {
        if forceLayout {
            panel.contentView?.layoutSubtreeIfNeeded()
        }

        let targetFrame = frameForMode(viewModel.effectiveMode, in: panel, measureContent: viewModel.effectiveMode != .terminal)

        isRepositioning = true
        panel.setFrame(targetFrame, display: false)
        isRepositioning = false
    }

    private func clampedTerminalSize(for panel: NSPanel) -> NSSize {
        let visible = anchorScreenFrame.isEmpty
            ? (panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
            : anchorScreenFrame
        let metrics = currentMetrics()
        let w = min(metrics.terminalPanelWidth, max(480, visible.width - 32))
        let h = min(metrics.terminalPanelHeight, max(280, visible.height - 48))
        return NSSize(width: round(w / 2.0) * 2.0, height: round(h))
    }

    private func handleModeChanged(from oldMode: LauncherSearchMode, to newMode: LauncherSearchMode) {
        guard let panel, panel.isVisible else {
            restoreInputFocusAfterModeChange()
            return
        }

        if oldMode == .terminal || newMode == .terminal {
            animatePanelMorph(to: newMode, in: panel)
        } else {
            stopMorphAnimation()
            viewModel.morphWidth = nil
            viewModel.morphHeight = nil
            restoreInputFocusAfterModeChange()
        }
    }

    private func stopMorphAnimation() {
        morphGeneration &+= 1
        morphTimer?.invalidate()
        morphTimer = nil
        isAnimatingMorph = false
    }

    /// Smoothly morphs the SwiftUI content frame while `NSHostingController` keeps
    /// `.preferredContentSize` active and `windowDidResize` re-anchors top-center every frame.
    private func animatePanelMorph(to newMode: LauncherSearchMode, in panel: LauncherPanel) {
        stopMorphAnimation()
        let gen = morphGeneration
        isAnimatingMorph = true

        // Lock to the live panel's exact top-center so the input bar never drifts horizontally or vertically
        let startFrame = panel.frame
        anchorCenterX = startFrame.midX
        anchorTopY = startFrame.maxY
        if let screenFrame = panel.screen?.visibleFrame {
            anchorScreenFrame = screenFrame
            anchorMinY = screenFrame.minY + 24
        }

        let startW = startFrame.width
        let startH = startFrame.height

        let endW: CGFloat
        let endH: CGFloat
        if newMode == .terminal {
            let target = clampedTerminalSize(for: panel)
            endW = target.width
            endH = target.height
        } else {
            let metrics = currentMetrics()
            endW = metrics.panelWidth
            endH = metrics.fallbackPanelHeight(
                mode: newMode,
                resultCount: viewModel.results.count,
                maxVisibleResults: viewModel.maxVisibleResults
            )
        }

        // Seed SwiftUI frame at the exact current panel dimensions before the first tick
        viewModel.morphWidth = round(startW / 2.0) * 2.0
        viewModel.morphHeight = round(startH)

        // Keep input focus seamlessly on the top bar during morph
        restoreInputFocusAfterModeChange()

        let duration: CFTimeInterval = (newMode == .terminal) ? 0.36 : 0.26
        let startTime = CACurrentMediaTime()

        let refreshRate = Double(max(60, min(120, panel.screen?.maximumFramesPerSecond ?? 60)))
        let timer = Timer(timeInterval: 1.0 / refreshRate, repeats: true) { [weak self, weak panel] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard self.morphGeneration == gen else {
                    timer.invalidate()
                    return
                }
                guard let panel, panel.isVisible else {
                    timer.invalidate()
                    self.stopMorphAnimation()
                    return
                }

                let elapsed = CACurrentMediaTime() - startTime
                let rawT = min(1.0, max(0.0, elapsed / duration))
                // Smooth quartic ease-out: glides gently into the target size
                let eased = 1.0 - pow(1.0 - rawT, 4.0)

                // Even pixel rounding keeps horizontal center perfectly symmetric with zero 0.5pt jitter
                let curW = round((startW + (endW - startW) * eased) / 2.0) * 2.0
                let curH = round(startH + (endH - startH) * eased)

                self.viewModel.morphWidth = curW
                self.viewModel.morphHeight = curH

                if rawT >= 1.0 {
                    timer.invalidate()
                    self.stopMorphAnimation()
                    if self.viewModel.effectiveMode == .terminal {
                        self.viewModel.morphWidth = endW
                        self.viewModel.morphHeight = endH
                    } else {
                        self.viewModel.morphWidth = nil
                        self.viewModel.morphHeight = nil
                    }
                    self.restoreInputFocusAfterModeChange()
                }
            }
        }
        morphTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func updateTerminalDimensionsIfVisible() {
        guard isVisible, viewModel.effectiveMode == .terminal, let panel, !isAnimatingMorph else { return }
        let target = clampedTerminalSize(for: panel)
        viewModel.morphWidth = target.width
        viewModel.morphHeight = target.height
    }

    private func reanchorTopEdge(of panel: NSPanel) {
        guard let centerX = anchorCenterX, let topY = anchorTopY else { return }
        let frame = panel.frame
        let visible = anchorScreenFrame.isEmpty
            ? (panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
            : anchorScreenFrame

        var x = round(centerX - frame.width / 2.0)
        var y = round(max(anchorMinY, topY - frame.height))
        if let visible {
            let minX = visible.minX + 16
            let maxX = max(minX, visible.maxX - frame.width - 16)
            x = min(max(x, minX), maxX)
            let minY = visible.minY + 24
            let maxY = max(minY, visible.maxY - frame.height - 16)
            y = min(max(y, minY), maxY)
        }
        guard abs(frame.origin.x - x) > 0.5 || abs(frame.origin.y - y) > 0.5 else { return }
        isRepositioning = true
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        isRepositioning = false
    }

    private func restoreInputFocusAfterModeChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if self.viewModel.effectiveMode == .terminal && self.viewModel.terminalSession.isFullscreenTerminalActive {
                if let screenView = Self.findTerminalScreenView(in: panel.contentView) {
                    panel.makeFirstResponder(screenView)
                }
                return
            }
            if let textField = Self.findFirstTextField(in: panel.contentView) {
                panel.makeFirstResponder(textField)
                // Ensure AppKit's live field editor drops any stripped mode prefix (" ", "f ", "'", "k ", "cb ", "t ").
                let expected = self.viewModel.query
                if textField.stringValue != expected {
                    textField.stringValue = expected
                }
                if let editor = textField.currentEditor() {
                    if editor.string != expected {
                        editor.string = expected
                    }
                    let end = (editor.string as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
            } else if let textView = Self.findFirstEditableTextView(in: panel.contentView) {
                panel.makeFirstResponder(textView)
                let expected = self.viewModel.query
                if textView.string != expected {
                    textView.string = expected
                }
                let end = (textView.string as NSString).length
                textView.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    private static func findTerminalScreenView(in view: NSView?) -> TerminalScreenNSView? {
        guard let view else { return nil }
        if let tv = view as? TerminalScreenNSView {
            return tv
        }
        for sub in view.subviews {
            if let found = findTerminalScreenView(in: sub) {
                return found
            }
        }
        return nil
    }

    private static func findFirstEditableTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let tv = view as? NSTextView, tv.isEditable {
            return tv
        }
        for sub in view.subviews {
            if let found = findFirstEditableTextView(in: sub) {
                return found
            }
        }
        return nil
    }

    private static func findFirstTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let tf = view as? NSTextField, tf.isEditable {
            return tf
        }
        for sub in view.subviews {
            if let found = findFirstTextField(in: sub) {
                return found
            }
        }
        return nil
    }

    // MARK: - Action Execution

    private func execute(_ item: LauncherResultKind, alternate: Bool) {
        let targetApp = previousApp

        switch item {
        case .app(let app):
            viewModel.frecency.recordUse(id: app.id, query: viewModel.query)
            hide(restoreFocus: false)
            switch app.kind {
            case .application:
                let url = URL(fileURLWithPath: app.path)
                if alternate {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                }
            case .systemSetting(let urlString):
                if let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                }
            }

        case .file(let hit):
            let parsedTerm = ParsedLauncherQuery.parse(
                viewModel.query,
                forcedMode: viewModel.activeTab == .all ? nil : viewModel.activeTab,
                notePrefixes: viewModel.quickNotePrefixes
            ).term
            viewModel.frecency.recordUse(id: hit.id, query: parsedTerm)
            hide(restoreFocus: false)
            let url = URL(fileURLWithPath: hit.path)
            if alternate {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }

        case .clipboard(let entry):
            let shouldAutoPaste = getConfig().autoPasteClipboard && !alternate
            hide(restoreFocus: false)
            viewModel.clipboardMonitor.copyAndOptionallyPaste(
                entry,
                autoPaste: shouldAutoPaste,
                targetApp: targetApp,
                actions: actions
            )
            if !shouldAutoPaste {
                toast.show(message: "クリップボードにコピーしました")
            }

        case .command(let cmd):
            viewModel.frecency.recordUse(id: cmd.id, query: viewModel.query)
            hide(restoreFocus: false)
            switch cmd.action {
            case .openFacetSettings:
                onOpenFacetSettings()
            case .toggleAppearance:
                actions.perform(.toggleAppearance)
            case .toggleAntiSleep:
                actions.perform(.toggleAntiSleep)
            case .lockScreen:
                actions.perform(.lockScreen)
            case .startScreenSaver:
                actions.perform(.startScreenSaver)
            case .openClipboardHistory:
                show(mode: .clipboard)
            case .openNotesBoard:
                onOpenNotesBoard()
            case .openQuickTerminal:
                show(mode: .terminal)
            }
        }
    }
}
