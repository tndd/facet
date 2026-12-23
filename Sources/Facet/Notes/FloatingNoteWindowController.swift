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
            .map { notes in notes.filter { $0.isFloating && !$0.isTrashed }.map(\.id) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] floatingIDs in
                self?.syncPanels(with: floatingIDs)
            }
        syncPanels(with: store.floatingNotes.map(\.id))
    }

    func owns(_ candidate: NSWindow) -> Bool {
        panels.values.contains { $0 === candidate || candidate.sheetParent === $0 }
    }

    func focus(noteID: UUID) {
        if let panel = panels[noteID] {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func syncPanels(with orderedFloatingIDs: [UUID]) {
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
            panel.makeKeyAndOrderFront(nil)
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

private struct FloatingStickyNoteView: View {
    let noteID: UUID
    @ObservedObject var store: NoteStore
    let onDockToBoard: () -> Void
    let onOpenBoard: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var localTitle: String = ""
    @State private var localBody: String = ""
    @State private var didLoadInitial: Bool = false
    @State private var isHovered: Bool = false
    @State private var showColorPopover: Bool = false

    private var toolbarVisible: Bool {
        isHovered || showColorPopover
    }

    var body: some View {
        if let note = store.note(id: noteID) {
            VStack(alignment: .leading, spacing: 0) {
                // Header toolbar cleared past top-left close button
                HStack(spacing: 3) {
                    Spacer(minLength: 32)

                    NoteIconButton(
                        systemName: "paintpalette",
                        helpText: "背景色を変更",
                        isActive: showColorPopover,
                        activeColor: note.color == .neutral ? .accentColor : note.color.swatchColor,
                        size: 24,
                        iconSize: 11
                    ) {
                        showColorPopover.toggle()
                    }
                    .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                        NoteColorPickerPopover(selectedColor: note.color) { color in
                            store.setColor(id: noteID, color: color)
                            showColorPopover = false
                        }
                    }

                    NoteIconButton(
                        systemName: note.isPinned ? "pin.fill" : "pin",
                        helpText: note.isPinned ? "ピン留めを解除" : "ボード上部にピン留め",
                        isActive: note.isPinned,
                        activeColor: Color(red: 0.92, green: 0.65, blue: 0.12),
                        size: 24,
                        iconSize: 11
                    ) {
                        store.togglePin(id: noteID)
                    }

                    NoteIconButton(
                        systemName: "square.grid.2x2",
                        helpText: "メモボードを開く",
                        size: 24,
                        iconSize: 11
                    ) {
                        onOpenBoard()
                    }

                    NoteIconButton(
                        systemName: "arrow.down.right.and.arrow.up.left",
                        helpText: "ボードに戻す",
                        size: 24,
                        iconSize: 10.5
                    ) {
                        onDockToBoard()
                    }
                }
                .opacity(toolbarVisible ? 1.0 : 0.45)
                .padding(.top, 5)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

                TextField("タイトル", text: $localTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .onChange(of: localTitle) { _, newVal in
                        guard didLoadInitial else { return }
                        store.updateNote(noteID) { $0.title = newVal }
                    }

                PlaceholderTextEditor(
                    text: $localBody,
                    placeholder: "メモを入力…",
                    fontSize: 13,
                    lineSpacing: 3.5
                )
                .padding(.horizontal, 10)
                .padding(.bottom, note.labels.isEmpty ? 10 : 4)
                .onChange(of: localBody) { _, newVal in
                    guard didLoadInitial else { return }
                    store.updateNote(noteID) { $0.body = newVal }
                }

                if !note.labels.isEmpty {
                    FlowTagLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(note.labels, id: \.self) { label in
                            NoteLabelChip(name: label, onRemove: {
                                store.removeLabel(label, from: noteID)
                            })
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(note.color.cardBackground(for: colorScheme))
            .onDisappear {
                store.syncInlineHashtags(for: noteID)
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.16)) {
                    isHovered = hovering
                }
            }
            .onAppear {
                if !didLoadInitial {
                    localTitle = note.title
                    localBody = note.body
                    didLoadInitial = true
                }
            }
            .onChange(of: note.title) { _, external in
                if external != localTitle { localTitle = external }
            }
            .onChange(of: note.body) { _, external in
                if external != localBody { localBody = external }
            }
        } else {
            EmptyView()
        }
    }
}
