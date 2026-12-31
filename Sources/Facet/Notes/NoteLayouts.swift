import AppKit
import SwiftUI
import FacetCore

// MARK: - Zero-Overhead Frame Anchor Bridge (for Google Keep Card Zoom Transition)

/// Holds a weak reference to an underlying NSView so card coordinates can be queried
/// on demand (e.g. on click / close) without triggering SwiftUI state updates while scrolling.
final class NoteViewAnchorBox {
    weak var view: NSView?

    func frame(in rootBox: NoteViewAnchorBox) -> CGRect? {
        guard let source = view, let root = rootBox.view,
              source.window != nil, source.window === root.window else {
            return nil
        }
        let rect = source.convert(source.bounds, to: root)
        guard rect.width > 1, rect.height > 1 else { return nil }
        return rect
    }
}

private final class FlippedAnchorNSView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassthroughAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Transparent AppKit view placed behind the board root (with `isFlipped = true`) or behind a note card.
struct NoteViewAnchorReporter: NSViewRepresentable {
    let box: NoteViewAnchorBox
    var isFlippedRoot: Bool = false

    func makeNSView(context: Context) -> NSView {
        let view: NSView = isFlippedRoot ? FlippedAnchorNSView() : PassthroughAnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

// MARK: - Responsive Waterfall Masonry Layout (Google Keep Style)

struct MasonryLayout: Layout {
    var minColumnWidth: CGFloat = 230
    var maxColumns: Int = 5
    var spacing: CGFloat = 14
    var forcedColumns: Int? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let availableWidth = resolvedWidth(from: proposal.width)
        let cols = columnCount(for: availableWidth)
        let colWidth = columnWidth(for: availableWidth, columns: cols)

        var heights = Array(repeating: CGFloat(0), count: cols)
        for subview in subviews {
            let col = shortestColumnIndex(in: heights)
            let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
            heights[col] += (heights[col] > 0 ? spacing : 0) + size.height
        }
        return CGSize(width: availableWidth, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let availableWidth = max(1, bounds.width)
        let cols = columnCount(for: availableWidth)
        let colWidth = columnWidth(for: availableWidth, columns: cols)

        var heights = Array(repeating: CGFloat(0), count: cols)
        for subview in subviews {
            let col = shortestColumnIndex(in: heights)
            let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
            let x = bounds.minX + CGFloat(col) * (colWidth + spacing)
            let y = bounds.minY + heights[col] + (heights[col] > 0 ? spacing : 0)

            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: colWidth, height: size.height)
            )
            heights[col] = (y - bounds.minY) + size.height
        }
    }

    private func resolvedWidth(from proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite, proposed > 0 else { return 680 }
        return proposed
    }

    private func columnCount(for width: CGFloat) -> Int {
        if let forced = forcedColumns {
            return max(1, forced)
        }
        let raw = Int(floor((width + spacing) / (minColumnWidth + spacing)))
        return max(1, min(maxColumns, raw))
    }

    private func columnWidth(for width: CGFloat, columns: Int) -> CGFloat {
        let totalSpacing = spacing * CGFloat(max(0, columns - 1))
        return max(140, (width - totalSpacing) / CGFloat(columns))
    }

    private func shortestColumnIndex(in heights: [CGFloat]) -> Int {
        var bestIdx = 0
        var bestHeight = heights[0]
        for idx in 1..<heights.count {
            if heights[idx] < bestHeight - 0.5 {
                bestHeight = heights[idx]
                bestIdx = idx
            }
        }
        return bestIdx
    }
}

// MARK: - Wrapping Flow Layout for Label Chips

struct FlowTagLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let maxWidth = (proposal.width ?? 240).isFinite ? max(60, proposal.width ?? 240) : 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
