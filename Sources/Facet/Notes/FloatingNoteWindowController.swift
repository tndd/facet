import AppKit
import SwiftUI
import Combine
import FacetCore

/// Manages independent floating sticky note windows for notes whose `isFloating` flag is true.
@MainActor
final class FloatingNoteWindowController: NSObject, NSWindowDelegate {
    private let store: NoteStore
    private let onOpenBoard: () -> Void
    private var panels: [UUID: NSPanel] = [:]
    private var cancellable: AnyCancellable?
    private var isSyncing = false

    init(store: NoteStore, onOpenBoard: @escaping () -> Void) {
        self.store = store
        self.onOpenBoard = onOpenBoard
        super.init()

        // Only resync panels when the set of active floating note IDs actually changes
        cancellable = store.$notes
            .dropFirst()
            .map { notes in notes.filter { $0.isFloating && !$0.isTrashed }.map(\.id) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] floatingIDs in
                self?.syncPanels(with: floatingIDs, activateNew: true)
            }
    }

    /// Restores existing floating sticky notes after `applicationDidFinishLaunching` completes
    /// without stealing key focus from the user's active app.
    func start() {
        syncPanels(with: store.floatingNotes.map(\.id), activateNew: false)
    }

    func owns(_ candidate: NSWindow) -> Bool {
        panels.values.contains { $0 === candidate || candidate.sheetParent === $0 }
    }

    private func syncPanels(with orderedFloatingIDs: [UUID], activateNew: Bool) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let floatingSet = Set(orderedFloatingIDs)

        // Close panels for notes no longer floating
        for (id, panel) in panels where !floatingSet.contains(id) {
            panel.delegate = nil
            panel.close()
            panels.removeValue(forKey: id)
        }

        // Open panels for newly floated notes, cascading relative to currently open panels
        for id in orderedFloatingIDs where panels[id] == nil {
            let offset = CGFloat(panels.count % 8) * 28
            let panel = makePanel(for: id, cascadeOffset: offset)
            panels[id] = panel
            if activateNew {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFront(nil)
            }
        }
    }

    private func makePanel(for noteID: UUID, cascadeOffset: CGFloat) -> NSPanel {
        let initialSize = NSSize(width: 300, height: 260)
        let origin = initialOrigin(size: initialSize, cascadeOffset: cascadeOffset)

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: initialSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.identifier = NSUserInterfaceItemIdentifier(noteID.uuidString)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 230, height: 180)
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self

        let root = FloatingStickyNoteView(
            noteID: noteID,
            store: store,
            onDockToBoard: { [weak self] in
                self?.store.setFloating(id: noteID, false)
            },
            onOpenBoard: onOpenBoard
        )
        panel.contentView = NSHostingView(rootView: root)
        return panel
    }

    private func initialOrigin(size: NSSize, cascadeOffset: CGFloat) -> NSPoint {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = visible.maxX - size.width - 36 - cascadeOffset
        let y = visible.maxY - size.height - 60 - cascadeOffset
        return NSPoint(x: max(visible.minX + 20, x), y: max(visible.minY + 20, y))
    }

    func windowWillClose(_ notification: Notification) {
        guard !isSyncing,
              let panel = notification.object as? NSPanel,
              let raw = panel.identifier?.rawValue,
              let id = UUID(uuidString: raw) else {
            return
        }
        panels.removeValue(forKey: id)
        store.setFloating(id: id, false)
    }
}
