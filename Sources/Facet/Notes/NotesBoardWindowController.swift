import AppKit
import SwiftUI
import FacetCore

/// Custom NSWindow subclass that reliably routes Cmd+F (search), Cmd+N (new note),
/// and Cmd+\ (toggle sidebar) inside the Notes Board even when Facet runs as an
/// `.accessory` (LSUIElement) app and regardless of English / Japanese IME input source.
private final class NotesBoardWindow: NSWindow {
    var onScaleStep: ((Int) -> Void)?
    var onFocusSearch: (() -> Void)?
    var onFocusComposer: (() -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onEscape: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if (mods == .command || mods == [.command, .shift]), attachedSheet == nil {
            // Shift の位置が異なる JIS / US とテンキーのいずれでも、実際の記号で判定する。
            if let step = BoardZoom.step(event.charactersIgnoringModifiers) {
                onScaleStep?(step)
                return true
            }
        }
        if mods == .command, attachedSheet == nil {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f" || event.keyCode == 3 {
                onFocusSearch?()
                return true
            }
            if key == "n" || event.keyCode == 45 {
                onFocusComposer?()
                return true
            }
            if key == "\\" || key == "¥" {
                onToggleSidebar?()
                return true
            }
            if key == "," || event.keyCode == 43 {
                onOpenSettings?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let hasSheet = attachedSheet != nil
            let hasPopoverOrChild = !(childWindows?.isEmpty ?? true)
            let isComposingIME = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
            if mods.isEmpty && !hasSheet && !hasPopoverOrChild && !isComposingIME {
                if onEscape?() == true {
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

/// Independent Notes Board window opened via the launcher (`note` / `keep`),
/// menu bar context menu, or Facet's メモ settings pane.
@MainActor
final class NotesBoardWindowController: NSObject, NSWindowDelegate {
    private let store: NoteStore
    private let defaults: UserDefaults
    private let frameAutosaveName: String
    private let onScaleChange: (Double) -> Void
    private let onOpenSettings: (() -> Void)?
    let commandBus = NotesBoardCommandBus()
    private var window: NotesBoardWindow?

    init(
        store: NoteStore,
        defaults: UserDefaults = .standard,
        frameAutosaveName: String = "FacetNotesBoardWindowV2",
        initialDetailUIScale: Double = NotesConfig.defaultDetailUIScale,
        initialBodyFontSizePx: Double = NotesConfig.defaultBodyFontSizePx,
        initialQuickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes,
        onScaleChange: @escaping (Double) -> Void,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.store = store
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.onScaleChange = onScaleChange
        self.onOpenSettings = onOpenSettings
        super.init()
        self.commandBus.detailUIScale = initialDetailUIScale
        self.commandBus.bodyFontSizePx = initialBodyFontSizePx
        self.commandBus.quickNotePrefixes = initialQuickNotePrefixes
        self.commandBus.onOpenSettings = onOpenSettings
    }

    func updateDetailUIScale(_ scale: Double) {
        if abs(commandBus.detailUIScale - scale) > 0.001 {
            commandBus.detailUIScale = scale
        }
    }

    func updateBodyFontSizePx(_ px: Double) {
        if abs(commandBus.bodyFontSizePx - px) > 0.01 {
            commandBus.bodyFontSizePx = px
        }
    }

    func updateQuickNotePrefixes(_ prefixes: [String]) {
        if commandBus.quickNotePrefixes != prefixes {
            commandBus.quickNotePrefixes = prefixes
        }
    }

    func owns(_ candidate: NSWindow) -> Bool {
        guard let window else { return false }
        return candidate === window || candidate.sheetParent === window
    }

    /// 表示はせず、中身を載せたウィンドウを用意する。
    @discardableResult
    func prepareWindow() -> NSWindow {
        let win = ensureWindow()
        if win.contentView == nil {
            attachContentView(to: win)
        }
        return win
    }

    func show() {
        let win = prepareWindow()
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        win.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NotesBoardWindow, win === window else { return }
        // Detach SwiftUI hosting tree first so NoteComposerView / NoteEditorSheet onDisappear hooks
        // commit any active draft and sync inline hashtags before flushing to disk.
        win.contentView = nil
        commandBus.isComposerExpanded = false
        commandBus.onEscape = nil
        commandBus.onRequestCloseEditor = nil
        store.flush()
    }

    private func attachContentView(to win: NotesBoardWindow) {
        let view = NotesBoardView(store: store, commandBus: commandBus)
            .defaultAppStorage(defaults)
        win.contentView = NSHostingView(rootView: view)
    }

    private func ensureWindow() -> NotesBoardWindow {
        if let window { return window }
        let win = NotesBoardWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Facet メモ"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 680, height: 460)
        win.isReleasedWhenClosed = false
        win.delegate = self

        let restored = win.setFrameUsingName(frameAutosaveName)
        win.setFrameAutosaveName(frameAutosaveName)
        if !restored {
            win.center()
        }

        win.onScaleStep = { [weak self] delta in
            guard let self else { return }
            let current = self.commandBus.detailUIScale
            let next = NotesConfig.steppedDetailUIScale(from: current, deltaPercent: delta)
            if next != current { self.onScaleChange(next) }
        }
        win.onFocusSearch = { [weak self] in
            self?.commandBus.requestFocusSearch()
        }
        win.onFocusComposer = { [weak self] in
            self?.commandBus.requestFocusComposer()
        }
        win.onToggleSidebar = { [weak self] in
            self?.commandBus.requestToggleSidebar()
        }
        win.onOpenSettings = { [weak self] in
            self?.onOpenSettings?()
        }
        win.onEscape = { [weak self] in
            self?.commandBus.onEscape?() ?? false
        }
        commandBus.onCloseWindow = { [weak win] in
            win?.performClose(nil)
        }

        attachContentView(to: win)
        self.window = win
        return win
    }
}

enum BoardZoom {
    static func step(_ symbol: String?) -> Int? {
        switch symbol {
        case "+", "=", "＋", "＝": return NotesConfig.detailUIScaleStepPercent
        case "-", "−", "－": return -NotesConfig.detailUIScaleStepPercent
        default: return nil
        }
    }

    static func percent(_ scale: Double) -> Int { Int((scale * 100).rounded()) }
}
