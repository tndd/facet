import AppKit
import SwiftUI
import Combine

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

        cancellable = store.$notes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notes in
                self?.syncPanels(with: notes)
            }
        syncPanels(with: store.notes)
    }

    func focus(noteID: UUID) {
        if let panel = panels[noteID] {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func syncPanels(with notes: [NoteItem]) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let floatingIDs = Set(notes.filter(\.isFloating).map(\.id))

        // Close panels for notes no longer floating
        for (id, panel) in panels where !floatingIDs.contains(id) {
            panel.delegate = nil
            panel.close()
            panels.removeValue(forKey: id)
        }

        // Open panels for newly floated notes
        var cascadeOffset: CGFloat = 0
        for note in notes where note.isFloating {
            if panels[note.id] == nil {
                let panel = makePanel(for: note.id, cascadeOffset: cascadeOffset)
                panels[note.id] = panel
                panel.makeKeyAndOrderFront(nil)
                cascadeOffset += 26
            }
        }
    }

    private func makePanel(for noteID: UUID, cascadeOffset: CGFloat) -> NSPanel {
        let initialSize = NSSize(width: 280, height: 240)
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
        panel.minSize = NSSize(width: 220, height: 170)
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

private struct FloatingStickyNoteView: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    let onDockToBoard: () -> Void
    let onOpenBoard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let note = store.note(id: noteID) {
            VStack(alignment: .leading, spacing: 6) {
                // Header toolbar (kept clear of window close button)
                HStack(spacing: 6) {
                    Spacer()

                    ForEach(NoteColor.allCases) { c in
                        Circle()
                            .fill(c.dotColor)
                            .frame(width: 9, height: 9)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(note.color == c ? 0.65 : 0.15), lineWidth: note.color == c ? 1.2 : 0.5)
                            )
                            .onTapGesture {
                                store.setColor(id: noteID, color: c)
                            }
                            .help(c.label)
                    }

                    Button {
                        store.togglePin(id: noteID)
                    } label: {
                        Image(systemName: note.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 11))
                            .foregroundStyle(note.isPinned ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("ボード上部にピン留め")

                    Button {
                        onOpenBoard()
                    } label: {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("メモボードを開く")

                    Button {
                        onDockToBoard()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("ボードに戻す")
                }
                .padding(.top, 8)
                .padding(.horizontal, 12)

                TextField(
                    "タイトル",
                    text: Binding(
                        get: { store.note(id: noteID)?.title ?? "" },
                        set: { newVal in store.updateNote(noteID) { $0.title = newVal } }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .padding(.horizontal, 12)

                TextEditor(
                    text: Binding(
                        get: { store.note(id: noteID)?.body ?? "" },
                        set: { newVal in store.updateNote(noteID) { $0.body = newVal } }
                    )
                )
                .font(.system(size: 12.5))
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(note.color.cardBackground(for: colorScheme))
        } else {
            EmptyView()
        }
    }
}
