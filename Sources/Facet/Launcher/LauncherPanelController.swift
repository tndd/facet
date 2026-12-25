import AppKit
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
    private let onSaveQuickNote: (String, NoteColor) -> Void
    private let onOpenNotesBoard: () -> Void

    private let inputSourceSwitcher = InputSourceSwitcher()
    private let toast = LauncherToast()
    private var keyHandler: LauncherKeyHandler!
    private var panel: LauncherPanel?
    private var previousApp: NSRunningApplication?
    private var anchorCenterX: CGFloat?
    private var anchorTopY: CGFloat?
    private var anchorMinY: CGFloat = 40
    private var isRepositioning = false

    var isVisible: Bool { panel?.isVisible == true }

    init(
        viewModel: LauncherViewModel,
        actions: SystemActions,
        getConfig: @escaping () -> LauncherConfig,
        onOpenFacetSettings: @escaping () -> Void,
        onSaveQuickNote: @escaping (String, NoteColor) -> Void = { _, _ in },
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
        viewModel.onModeChanged = { [weak self] _ in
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
        viewModel.prepareForOpen(initialMode: mode)
        captureAnchorForCurrentScreen()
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
            self.positionPanel(panel, forceLayout: true)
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
        keyHandler.remove()
        viewModel.cleanupOnClose()
        inputSourceSwitcher.restorePreviousIfNeeded()
        panel?.orderOut(nil)
        anchorCenterX = nil
        anchorTopY = nil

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

        let metrics = LauncherLayoutMetrics(windowScale: viewModel.windowScale, widthScale: viewModel.widthScale)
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
        anchorCenterX = visible.midX
        anchorTopY = visible.maxY - min(180, visible.height * 0.18)
        anchorMinY = visible.minY + 40
    }

    private func positionPanel(_ panel: NSPanel, forceLayout: Bool) {
        if anchorCenterX == nil || anchorTopY == nil {
            captureAnchorForCurrentScreen()
        }
        guard let centerX = anchorCenterX, let topY = anchorTopY else { return }

        if forceLayout {
            panel.contentView?.layoutSubtreeIfNeeded()
        }

        let metrics = LauncherLayoutMetrics(windowScale: viewModel.windowScale, widthScale: viewModel.widthScale)
        let fallbackWidth = metrics.panelWidth
        let fallbackHeight = metrics.fallbackPanelHeight(
            mode: viewModel.effectiveMode,
            resultCount: viewModel.results.count,
            maxVisibleResults: viewModel.maxVisibleResults
        )

        let measured = panel.contentView?.fittingSize ?? .zero
        let width = measured.width > 100 ? round(measured.width) : fallbackWidth
        let height = measured.height > 30 ? round(measured.height) : fallbackHeight

        let x = round(centerX - width / 2.0)
        let y = round(max(anchorMinY, topY - height))

        isRepositioning = true
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
        isRepositioning = false
    }

    private func reanchorTopEdge(of panel: NSPanel) {
        guard let centerX = anchorCenterX, let topY = anchorTopY else { return }
        let frame = panel.frame
        let x = round(centerX - frame.width / 2.0)
        let y = round(max(anchorMinY, topY - frame.height))
        guard abs(frame.origin.x - x) > 0.5 || abs(frame.origin.y - y) > 0.5 else { return }
        isRepositioning = true
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        isRepositioning = false
    }

    private func restoreInputFocusAfterModeChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if let textField = Self.findFirstTextField(in: panel.contentView) {
                panel.makeFirstResponder(textField)
                // Ensure AppKit's live field editor drops any stripped mode prefix (" ", "f ", "'", "k ", "cb ").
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
            }
        }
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
                forcedMode: viewModel.activeTab == .all ? nil : viewModel.activeTab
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
            }
        }
    }
}
