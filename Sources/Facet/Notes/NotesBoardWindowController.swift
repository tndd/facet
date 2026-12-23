import AppKit
import SwiftUI

/// Custom NSWindow subclass that reliably routes Cmd+F (search) and Cmd+N (new note)
/// inside the Notes Board even when Facet runs as an `.accessory` (LSUIElement) app
/// and regardless of English / Japanese IME input source.
private final class NotesBoardWindow: NSWindow {
    var onFocusSearch: (() -> Void)?
    var onFocusComposer: (() -> Void)?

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
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Independent Notes Board window opened via the launcher (`note`),
/// menu bar context menu, or Facet's メモ settings pane.
@MainActor
final class NotesBoardWindowController: NSObject, NSWindowDelegate {
    private let store: NoteStore
    private let commandBus = NotesBoardCommandBus()
    private var window: NotesBoardWindow?

    private static let frameAutosaveName = "FacetNotesBoardWindow"

    init(store: NoteStore) {
        self.store = store
        super.init()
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
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    private func ensureWindow() -> NotesBoardWindow {
        if let window { return window }
        let win = NotesBoardWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Facet メモ"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 560, height: 420)
        win.isReleasedWhenClosed = false
        win.delegate = self

        // Restore saved frame cleanly; only center on first-ever launch
        let restored = win.setFrameUsingName(Self.frameAutosaveName)
        win.setFrameAutosaveName(Self.frameAutosaveName)
        if !restored {
            win.center()
        }

        win.onFocusSearch = { [weak self] in
            self?.commandBus.requestFocusSearch()
        }
        win.onFocusComposer = { [weak self] in
            self?.commandBus.requestFocusComposer()
        }

        let view = NotesBoardView(store: store, commandBus: commandBus)
        win.contentView = NSHostingView(rootView: view)
        self.window = win
        return win
    }
}
