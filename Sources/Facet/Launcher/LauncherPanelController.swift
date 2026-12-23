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
    private let isStaging: Bool
    private let getConfig: () -> LauncherConfig
    private let onOpenFacetSettings: () -> Void
    private let onSaveQuickNote: (String, NoteColor) -> Void
    private let onOpenNotesBoard: () -> Void

    private let inputSourceSwitcher = InputSourceSwitcher()
    private var panel: LauncherPanel?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    private var anchorCenterX: CGFloat?
    private var anchorTopY: CGFloat?
    private var anchorMinY: CGFloat = 40
    private var isRepositioning = false

    var isVisible: Bool { panel?.isVisible == true }

    init(
        viewModel: LauncherViewModel,
        actions: SystemActions,
        isStaging: Bool,
        getConfig: @escaping () -> LauncherConfig,
        onOpenFacetSettings: @escaping () -> Void,
        onSaveQuickNote: @escaping (String, NoteColor) -> Void = { _, _ in },
        onOpenNotesBoard: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.actions = actions
        self.isStaging = isStaging
        self.getConfig = getConfig
        self.onOpenFacetSettings = onOpenFacetSettings
        self.onSaveQuickNote = onSaveQuickNote
        self.onOpenNotesBoard = onOpenNotesBoard
        super.init()

        viewModel.onRequestExecute = { [weak self] item, alternate in
            self?.execute(item, alternate: alternate)
        }
        viewModel.onRequestClose = { [weak self] in
            self?.hide(restoreFocus: true)
        }
        viewModel.onModeChanged = { [weak self] _ in
            self?.restoreInputFocusAfterModeChange()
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
        installKeyMonitor()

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
        removeKeyMonitor()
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

        let hosting = NSHostingController(rootView: LauncherView(vm: viewModel, isStaging: isStaging))
        hosting.sizingOptions = [.preferredContentSize]

        let scale = CGFloat(viewModel.windowScale) * LauncherView.baseScale
        let width = round(LauncherView.baseWidth * scale * CGFloat(viewModel.widthScale))
        let created = LauncherPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: round(60 * scale)),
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

        let scale = CGFloat(viewModel.windowScale) * LauncherView.baseScale
        let fallbackWidth = round(LauncherView.baseWidth * scale * CGFloat(viewModel.widthScale))
        let fallbackHeaderHeight = round(56 * scale)
        let fallbackHeight: CGFloat
        if viewModel.effectiveMode == .clipboard {
            fallbackHeight = fallbackHeaderHeight + round(320 * scale)
        } else if viewModel.effectiveMode == .note {
            fallbackHeight = fallbackHeaderHeight + round(38 * scale)
        } else if viewModel.results.isEmpty {
            fallbackHeight = fallbackHeaderHeight
        } else {
            let count = max(1, min(viewModel.results.count, viewModel.maxVisibleResults))
            fallbackHeight = fallbackHeaderHeight + CGFloat(count) * round(48 * scale) + round(12 * scale)
        }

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

    // MARK: - IME-Safe Local Key Monitor

    private func installKeyMonitor() {
        removeKeyMonitor()
        viewModel.isCommandHeld = NSEvent.modifierFlags.contains(.command)
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            self.viewModel.isCommandHeld = event.modifierFlags.contains(.command)
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            guard event.window === panel else { return event }

            // CRITICAL for Japanese IME: while marked text (未確定変換) exists, let IME handle all keys!
            if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
                return event
            }

            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let isNoteMode = self.viewModel.effectiveMode == .note

            switch event.keyCode {
            case 43: // Cmd+, -> open Facet Launcher settings
                if mods == .command {
                    self.openSettingsFromLauncher()
                    return nil
                }

            case 53: // Esc -> return to All mode from Files/Clipboard/Note, otherwise hide launcher
                if self.viewModel.effectiveMode != .all {
                    self.viewModel.returnToAllMode()
                } else {
                    self.hide(restoreFocus: true)
                }
                return nil

            case 125: // Down Arrow (let multiline note editor navigate lines naturally)
                if !isNoteMode && mods.isEmpty {
                    self.viewModel.moveSelection(delta: 1)
                    return nil
                }

            case 126: // Up Arrow (let multiline note editor navigate lines naturally)
                if !isNoteMode && mods.isEmpty {
                    self.viewModel.moveSelection(delta: -1)
                    return nil
                }

            case 48: // Tab -> cycle All / Clipboard (ignored in note mode to protect draft text)
                if mods.isEmpty {
                    if !isNoteMode {
                        self.viewModel.cycleTab()
                    }
                    return nil
                }

            case 36, 76: // Return / Keypad Enter
                if isNoteMode {
                    if mods == .command || mods == .shift {
                        // Cmd+Return or Shift+Return -> insert newline inside quick note
                        if let textView = panel.firstResponder as? NSTextView {
                            textView.insertText("\n", replacementRange: textView.selectedRange())
                        } else {
                            self.viewModel.query.append("\n")
                        }
                        return nil
                    } else if mods.isEmpty {
                        // Return -> save quick note & close (no sticky, no board)
                        let body = self.viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !body.isEmpty {
                            self.onSaveQuickNote(body, self.viewModel.quickNoteColor)
                        }
                        self.hide(restoreFocus: true)
                        return nil
                    }
                    return nil
                }
                if mods.isEmpty {
                    self.viewModel.activateSelected(alternate: false)
                    return nil
                } else if mods == .command {
                    self.viewModel.activateSelected(alternate: true)
                    return nil
                }

            case 51: // Delete / Backspace
                if mods == .command && self.viewModel.effectiveMode == .clipboard {
                    self.viewModel.deleteSelectedClipboardEntry()
                    return nil
                }
                if mods.isEmpty && self.viewModel.effectiveMode != .all && self.viewModel.query.isEmpty {
                    self.viewModel.returnToAllMode()
                    return nil
                }

            case 45: // Ctrl+N -> down (let Cocoa cursor movement work in note mode)
                if !isNoteMode && mods == .control {
                    self.viewModel.moveSelection(delta: 1)
                    return nil
                }

            case 35: // Ctrl+P -> up (let Cocoa cursor movement work in note mode)
                if !isNoteMode && mods == .control {
                    self.viewModel.moveSelection(delta: -1)
                    return nil
                }

            default:
                // Cmd+1 .. Cmd+9 quick launch (disabled in note mode)
                if !isNoteMode && mods == .command, let digit = Self.digitIndex(for: event.keyCode) {
                    self.viewModel.activate(index: digit, alternate: false)
                    return nil
                }
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        viewModel.isCommandHeld = false
    }

    private static func digitIndex(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 0 // 1
        case 19: return 1 // 2
        case 20: return 2 // 3
        case 21: return 3 // 4
        case 23: return 4 // 5
        case 22: return 5 // 6
        case 26: return 6 // 7
        case 28: return 7 // 8
        case 25: return 8 // 9
        default: return nil
        }
    }

    private func restoreInputFocusAfterModeChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if let textField = Self.findFirstTextField(in: panel.contentView) {
                panel.makeFirstResponder(textField)
                if let editor = textField.currentEditor() {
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
