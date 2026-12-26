import AppKit
import SwiftUI

/// Custom NSWindow subclass that reliably routes Cmd+F (search), Cmd+N (new note),
/// and Cmd+\ (toggle sidebar) inside the Notes Board even when Facet runs as an
/// `.accessory` (LSUIElement) app and regardless of English / Japanese IME input source.
private final class NotesBoardWindow: NSWindow {
    var onFocusSearch: (() -> Void)?
    var onFocusComposer: (() -> Void)?
    var onToggleSidebar: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f" || event.keyCode == 3 {
                onFocusSearch?()
                return true
            }
            if key == "n" || event.keyCode == 45 {
                onFocusComposer?()
                return true
            }
            if key == "\\" || event.keyCode == 42 {
                onToggleSidebar?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Independent Notes Board window opened via the launcher (`note` / `keep`),
/// menu bar context menu, or Facet's メモ settings pane.
@MainActor
final class NotesBoardWindowController {
    private let store: NoteStore
    private let defaults: UserDefaults
    private let frameAutosaveName: String
    private let commandBus = NotesBoardCommandBus()
    private var window: NotesBoardWindow?

    init(
        store: NoteStore,
        defaults: UserDefaults = .standard,
        frameAutosaveName: String = "FacetNotesBoardWindowV2",
        initialDetailUIScale: Double = 1.0
    ) {
        self.store = store
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.commandBus.detailUIScale = initialDetailUIScale
    }

    func updateDetailUIScale(_ scale: Double) {
        if abs(commandBus.detailUIScale - scale) > 0.001 {
            commandBus.detailUIScale = scale
        }
    }

    func owns(_ candidate: NSWindow) -> Bool {
        guard let window else { return false }
        return candidate === window || candidate.sheetParent === window
    }

    func show() {
        let win = ensureWindow()
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        win.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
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

        let restored = win.setFrameUsingName(frameAutosaveName)
        win.setFrameAutosaveName(frameAutosaveName)
        if !restored {
            win.center()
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

        let view = NotesBoardView(store: store, commandBus: commandBus)
            .defaultAppStorage(defaults)
        win.contentView = NSHostingView(rootView: view)
        self.window = win
        return win
    }
}
