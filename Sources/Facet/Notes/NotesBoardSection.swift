import AppKit
import SwiftUI
import FacetCore

struct NotesSection: View {
    @ObservedObject var store: NoteStore
    let layoutMode: NotesBoardLayoutMode
    let editorID: UUID?
    let title: String?
    let items: [NoteItem]
    let open: (NoteItem, NoteViewAnchorBox) -> Void
    let selectLabel: (String) -> Void
    @Environment(\.notesUIScale) var s
    @Environment(\.notesFontScale) var fs

    var body: some View {
        VStack(alignment: .leading, spacing: nscaled(10, by: s)) {
            if let title {
                HStack(spacing: nscaled(6, by: s)) {
                    Text(title)
                        .font(.system(size: nfont(11, by: fs), weight: .semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                    Text("\(items.count)")
                        .font(.system(size: nfont(10.5, by: fs), weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, nscaled(4, by: s))
            }

            let labels = store.allLabels
            MasonryLayout(
                minColumnWidth: nscaled(228, by: s),
                maxColumns: 4,
                spacing: nscaled(14, by: s),
                forcedColumns: layoutMode == .list ? 1 : nil
            ) {
                ForEach(items) { note in
                    NoteCardView(
                        note: note,
                        availableLabels: labels,
                        isListLayout: layoutMode == .list,
                        isHiddenForHeroTransition: editorID == note.id,
                        actions: NoteCardActions(
                            onOpen: { anchor in
                                open(note, anchor)
                            },
                            onTogglePin: { store.togglePin(id: note.id) },
                            onToggleFloat: { store.toggleFloating(id: note.id) },
                            onToggleArchive: { store.toggleArchive(id: note.id) },
                            onSelectColor: { color in store.setColor(id: note.id, color: color) },
                            onToggleLabel: { label in store.toggleLabel(label, on: note.id) },
                            onCreateAndAddLabel: { newLabel in store.addLabel(newLabel, to: note.id) },
                            onRemoveLabel: { label in store.removeLabel(label, from: note.id) },
                            onTapLabel: { label in selectLabel(label) },
                            onDuplicate: { store.duplicateNote(id: note.id) },
                            onMoveToTrash: { store.moveToTrash(id: note.id) },
                            onRestoreFromTrash: { store.restoreFromTrash(id: note.id) },
                            onDeletePermanently: { store.deletePermanently(id: note.id) }
                        )
                    )
                }
            }
        }
        .frame(maxWidth: layoutMode == .list ? nscaled(600, by: s) : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

}
