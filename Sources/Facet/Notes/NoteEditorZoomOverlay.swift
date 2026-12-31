import AppKit
import SwiftUI
import FacetCore

// MARK: - Isolated GPU-Accelerated Card Zoom Editor Overlay

struct BoardEditing {
    private(set) var session: NoteEditorSession?

    @MainActor
    mutating func open(_ note: NoteItem, anchor: NoteViewAnchorBox, root: NoteViewAnchorBox) {
        session = NoteEditorSession(noteID: note.id, sourceFrame: anchor.frame(in: root), anchor: anchor)
    }

    mutating func close() { session = nil }
}

struct NoteEditorSession: Equatable {
    let noteID: UUID
    let sourceFrame: CGRect?
    let anchor: NoteViewAnchorBox

    static func == (lhs: NoteEditorSession, rhs: NoteEditorSession) -> Bool {
        lhs.noteID == rhs.noteID && lhs.sourceFrame == rhs.sourceFrame
    }
}

/// Self-contained overlay that owns all open/close animation state so the parent
/// `NotesBoardView` and its masonry grid are never re-evaluated during transitions.
/// Uses pure GPU transforms (`scaleEffect` + `offset` + `opacity`) over a Metal-cached
/// static preview during the 140–190ms motion, deferring heavy `TextEditor` (`NSTextView`)
/// creation until expansion completes and unmounting it immediately when closing.
struct NoteEditorZoomOverlayView: View {
    private static let openDuration: Double = 0.19
    private static let closeDuration: Double = 0.14

    let note: NoteItem
    let sourceFrame: CGRect?
    let cardAnchor: NoteViewAnchorBox
    let rootAnchor: NoteViewAnchorBox
    @ObservedObject var store: NoteStore
    @ObservedObject var commandBus: NotesBoardCommandBus
    let onJumpToLabel: (String) -> Void
    let onDismissComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isExpanded: Bool = false
    @State private var isInteractive: Bool = false
    @State private var isClosing: Bool = false
    @State private var returnFrame: CGRect?
    @State private var fadeToCenter: Bool = false
    @State private var pendingWorkItem: DispatchWorkItem?

    private var metrics: NoteEditorLayoutMetrics {
        NoteEditorLayoutMetrics(uiScale: commandBus.detailUIScale, bodyFontSizePx: commandBus.bodyFontSizePx)
    }

    var body: some View {
        GeometryReader { geo in
            let m = metrics
            let boardSize = geo.size
            let targetWidth = min(m.sheetWidth, max(360, boardSize.width - 48))
            let targetHeight = min(m.sheetHeight, max(300, boardSize.height - 64))
            let cornerRadius = nscaled(12, by: m.scale)

            let anchorRect: CGRect? = fadeToCenter ? nil : (returnFrame ?? sourceFrame)
            let startScale: CGFloat = {
                guard let rect = anchorRect else { return 0.92 }
                return max(0.32, min(0.92, rect.width / max(1, targetWidth)))
            }()
            let startOffsetX: CGFloat = {
                guard let rect = anchorRect else { return 0 }
                return rect.midX - (boardSize.width / 2)
            }()
            let startOffsetY: CGFloat = {
                guard let rect = anchorRect else { return 0 }
                return rect.midY - (boardSize.height / 2)
            }()

            let currentScale: CGFloat = isExpanded ? 1.0 : startScale
            let currentOffsetX: CGFloat = isExpanded ? 0 : startOffsetX
            let currentOffsetY: CGFloat = isExpanded ? 0 : startOffsetY
            let cardOpacity: Double = (!isExpanded && anchorRect == nil) ? 0.0 : (isExpanded ? 1.0 : 0.88)

            ZStack {
                Color.black
                    .opacity(isExpanded ? (colorScheme == .dark ? 0.54 : 0.28) : 0.0)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        beginClose(returnToCard: true)
                    }

                Group {
                    if isInteractive {
                        NoteEditorSheet(
                            noteID: note.id,
                            store: store,
                            commandBus: commandBus,
                            overrideWidth: targetWidth,
                            overrideHeight: targetHeight,
                            onJumpToLabel: { label in
                                beginClose(returnToCard: false) {
                                    onJumpToLabel(label)
                                }
                            },
                            onClose: {
                                beginClose(returnToCard: true)
                            },
                            onCloseWithoutReturn: {
                                beginClose(returnToCard: false)
                            }
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(note.color.cardBorder(for: colorScheme, isHovered: true), lineWidth: 1.0)
                        )
                    } else {
                        NoteEditorStaticPreview(
                            note: note,
                            metrics: m,
                            width: targetWidth,
                            height: targetHeight
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(note.color.cardBorder(for: colorScheme, isHovered: true), lineWidth: 1.0)
                        )
                        .drawingGroup()
                    }
                }
                .frame(width: targetWidth, height: targetHeight)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.52 : 0.22),
                    radius: 22,
                    x: 0,
                    y: 10
                )
                .scaleEffect(currentScale)
                .offset(x: currentOffsetX, y: currentOffsetY)
                .opacity(cardOpacity)
            }
            .frame(width: boardSize.width, height: boardSize.height)
        }
        .onAppear {
            startOpenAnimation()
        }
        .onDisappear {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            commandBus.onRequestCloseEditor = nil
        }
    }

    private func startOpenAnimation() {
        fadeToCenter = (sourceFrame == nil)
        commandBus.onRequestCloseEditor = {
            beginClose(returnToCard: true)
        }

        DispatchQueue.main.async {
            guard !isClosing else { return }
            withAnimation(.timingCurve(0.2, 0.0, 0.0, 1.0, duration: Self.openDuration)) {
                isExpanded = true
            }
            let work = DispatchWorkItem {
                guard !isClosing else { return }
                isInteractive = true
            }
            pendingWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.openDuration, execute: work)
        }
    }

    private func beginClose(returnToCard: Bool, afterClose: (() -> Void)? = nil) {
        guard !isClosing else { return }
        isClosing = true
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        commandBus.onRequestCloseEditor = nil

        store.syncInlineHashtags(for: note.id)

        // Drop heavy AppKit TextEditor immediately before animating back to the card.
        isInteractive = false

        if returnToCard, let freshRect = cardAnchor.frame(in: rootAnchor) ?? sourceFrame {
            returnFrame = freshRect
            fadeToCenter = false
        } else {
            returnFrame = nil
            fadeToCenter = true
        }

        withAnimation(.timingCurve(0.3, 0.0, 0.8, 0.15, duration: Self.closeDuration)) {
            isExpanded = false
        }

        let work = DispatchWorkItem {
            onDismissComplete()
            afterClose?()
        }
        pendingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration + 0.01, execute: work)
    }
}
