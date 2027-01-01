import AppKit
import SwiftUI
import FacetCore

/// Manages the lifecycle, positioning, focus restoration, and IME-safe keyboard handling of the floating launcher.
/// Lazily constructs the panel on first open and holds zero timers/animations when hidden.
@MainActor
final class LauncherPanelController: NSObject, NSWindowDelegate {
    let viewModel: LauncherViewModel
    let actions: SystemActions
    let getConfig: () -> LauncherConfig
    let onOpenFacetSettings: () -> Void
    private let onSaveQuickNote: (String, NoteColor) -> Bool
    let onOpenNotesBoard: () -> Void

    private let inputSourceSwitcher = InputSourceSwitcher()
    let toast = LauncherToast()
    private var keyHandler: LauncherKeyHandler!
    private var panel: LauncherPanel?
    private var hostingController: NSHostingController<LauncherView>?
    var previousApp: NSRunningApplication?
    /// 表示中の位置の基準。開くたびに決め直す。
    private var anchor: LauncherPanelAnchor?
    private var isRepositioning = false
    private let morph = LauncherMorphAnimator()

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
        morph.stop()

        anchor = .underMouse()
        if mode == .terminal {
            let target = currentAnchor(for: panel).evenTerminalSize(viewModel.layoutMetrics)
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
            if !self.morph.isRunning {
                self.positionPanel(panel, forceLayout: true)
            }
            panel.makeKeyAndOrderFront(nil)
            if forceASCII {
                self.inputSourceSwitcher.switchToASCIIAndRememberCurrent()
            }
            LauncherInputFocus.focusTextField(in: panel)
        }
    }

    func hide(restoreFocus: Bool) {
        morph.stop()
        keyHandler.remove()
        viewModel.morphWidth = nil
        viewModel.morphHeight = nil
        viewModel.cleanupOnClose()
        inputSourceSwitcher.restorePreviousIfNeeded()
        panel?.orderOut(nil)
        anchor = nil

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

        let metrics = viewModel.layoutMetrics
        let created = LauncherPanel(
            contentViewController: hosting,
            size: NSSize(width: metrics.panelWidth, height: metrics.initialPanelHeight)
        )
        created.delegate = self
        created.onOpenSettingsShortcut = { [weak self] in
            guard let self else { return }
            self.openSettingsFromLauncher()
        }

        panel = created
        return created
    }

    private func openSettingsFromLauncher() {
        previousApp = nil
        hide(restoreFocus: false)
        DispatchQueue.main.async { [weak self] in
            self?.onOpenFacetSettings()
        }
    }

    private func currentAnchor(for panel: NSPanel) -> LauncherPanelAnchor {
        if let anchor { return anchor }
        let captured = LauncherPanelAnchor.underMouse() ?? LauncherPanelAnchor(
            screen: panel.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        )
        anchor = captured
        return captured
    }

    private func targetSize(in panel: NSPanel, anchor: LauncherPanelAnchor) -> NSSize {
        let metrics = viewModel.layoutMetrics
        if viewModel.effectiveMode == .terminal { return anchor.terminalSize(metrics) }
        let measured = panel.contentView?.fittingSize ?? .zero
        return NSSize(
            width: measured.width > 100 ? round(measured.width) : metrics.panelWidth,
            height: measured.height > 30 ? round(measured.height) : fallbackHeight(for: viewModel.effectiveMode)
        )
    }

    private func fallbackHeight(for mode: LauncherSearchMode) -> CGFloat {
        viewModel.layoutMetrics.fallbackPanelHeight(
            mode: mode,
            resultCount: viewModel.results.count,
            maxVisibleResults: viewModel.maxVisibleResults
        )
    }

    private func positionPanel(_ panel: NSPanel, forceLayout: Bool) {
        if forceLayout {
            panel.contentView?.layoutSubtreeIfNeeded()
        }

        let anchor = currentAnchor(for: panel)
        let size = targetSize(in: panel, anchor: anchor)
        let targetFrame = NSRect(origin: anchor.origin(for: size), size: size)

        isRepositioning = true
        panel.setFrame(targetFrame, display: false)
        isRepositioning = false
    }

    private func handleModeChanged(from oldMode: LauncherSearchMode, to newMode: LauncherSearchMode) {
        guard let panel, panel.isVisible else {
            restoreInputFocusAfterModeChange()
            return
        }

        if oldMode == .terminal || newMode == .terminal {
            animatePanelMorph(to: newMode, in: panel)
        } else {
            morph.stop()
            viewModel.morphWidth = nil
            viewModel.morphHeight = nil
            restoreInputFocusAfterModeChange()
        }
    }

    /// Smoothly morphs the SwiftUI content frame while `NSHostingController` keeps
    /// `.preferredContentSize` active and `windowDidResize` re-anchors top-center every frame.
    private func animatePanelMorph(to newMode: LauncherSearchMode, in panel: LauncherPanel) {
        // Lock to the live panel's exact top-center so the input bar never drifts horizontally or vertically
        let startFrame = panel.frame
        let screen = panel.screen?.visibleFrame ?? currentAnchor(for: panel).screen
        let locked = LauncherPanelAnchor(screen: screen, centerX: startFrame.midX, topY: startFrame.maxY, minY: screen.minY + 24)
        anchor = locked

        let metrics = viewModel.layoutMetrics
        let target = newMode == .terminal
            ? locked.evenTerminalSize(metrics)
            : NSSize(width: metrics.panelWidth, height: fallbackHeight(for: newMode))

        // Keep input focus seamlessly on the top bar during morph
        restoreInputFocusAfterModeChange()

        morph.start(
            from: startFrame.size,
            to: target,
            duration: newMode == .terminal ? 0.36 : 0.26,
            refreshRate: panel.screen?.maximumFramesPerSecond ?? 60,
            shouldContinue: { [weak panel] in panel?.isVisible == true },
            onFrame: { [weak self] size in
                self?.viewModel.morphWidth = size.width
                self?.viewModel.morphHeight = size.height
            },
            onFinish: { [weak self] in
                guard let self else { return }
                let staysFixed = viewModel.effectiveMode == .terminal
                viewModel.morphWidth = staysFixed ? target.width : nil
                viewModel.morphHeight = staysFixed ? target.height : nil
                restoreInputFocusAfterModeChange()
            }
        )
    }

    func updateTerminalDimensionsIfVisible() {
        guard isVisible, viewModel.effectiveMode == .terminal, let panel, !morph.isRunning else { return }
        let target = currentAnchor(for: panel).evenTerminalSize(viewModel.layoutMetrics)
        viewModel.morphWidth = target.width
        viewModel.morphHeight = target.height
    }

    private func reanchorTopEdge(of panel: NSPanel) {
        guard let anchor else { return }
        let frame = panel.frame
        let origin = anchor.origin(for: frame.size, keepingAbove: anchor.minY)
        guard abs(frame.origin.x - origin.x) > 0.5 || abs(frame.origin.y - origin.y) > 0.5 else { return }
        isRepositioning = true
        panel.setFrameOrigin(origin)
        isRepositioning = false
    }

    private func restoreInputFocusAfterModeChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            LauncherInputFocus.restore(in: panel, viewModel: self.viewModel)
        }
    }
}
