import AppKit
import SwiftUI

/// Independent Google Keep-style Notes Board window opened via the launcher (`note`)
/// or from Facet's メモ設定 pane. Deliberately separate from the Settings window.
@MainActor
final class NotesBoardWindowController: NSObject, NSWindowDelegate {
    private let store: NoteStore
    private var window: NSWindow?

    init(store: NoteStore) {
        self.store = store
        super.init()
    }

    func show() {
        let win = ensureWindow()
        win.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Facet メモ"
        win.titleVisibility = .visible
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 520, height: 380)
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("FacetNotesBoardWindow")
        win.center()
        win.delegate = self

        let view = NotesBoardView(store: store)
        win.contentView = NSHostingView(rootView: view)
        self.window = win
        return win
    }
}
