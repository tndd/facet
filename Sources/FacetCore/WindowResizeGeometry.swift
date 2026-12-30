import CoreGraphics

public enum ResizeHorizontalEdge: Equatable, Sendable { case left, none, right }
public enum ResizeVerticalEdge: Equatable, Sendable { case top, none, bottom }

public struct ResizeAnchor: Equatable, Sendable {
    public let horizontal: ResizeHorizontalEdge
    public let vertical: ResizeVerticalEdge

    public init(horizontal: ResizeHorizontalEdge, vertical: ResizeVerticalEdge) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    /// Divides the window into a 3x3 grid (with center falling back to bottom-right corner)
    /// so Alt+Drag anywhere inside a window intuitively resizes the nearest edge/corner!
    public static func detect(cursor: CGPoint, in windowFrame: CGRect) -> ResizeAnchor {
        guard windowFrame.width > 1, windowFrame.height > 1 else {
            return ResizeAnchor(horizontal: .right, vertical: .bottom)
        }
        let rx = (cursor.x - windowFrame.minX) / windowFrame.width
        let ry = (cursor.y - windowFrame.minY) / windowFrame.height

        let h: ResizeHorizontalEdge
        if rx < 0.33 { h = .left }
        else if rx > 0.67 { h = .right }
        else { h = .none }

        let v: ResizeVerticalEdge
        if ry < 0.33 { v = .top }
        else if ry > 0.67 { v = .bottom }
        else { v = .none }

        if h == .none && v == .none {
            return ResizeAnchor(horizontal: .right, vertical: .bottom)
        }
        return ResizeAnchor(horizontal: h, vertical: v)
    }
}

public enum WindowResizeGeometry {
    /// Computes updated window frame in macOS Accessibility top-left coordinate space.
    public static func resizedFrame(
        initial: CGRect,
        anchor: ResizeAnchor,
        delta: CGSize,
        minSize: CGSize = CGSize(width: 180, height: 120)
    ) -> CGRect {
        var minX = initial.minX
        var minY = initial.minY
        var width = initial.width
        var height = initial.height

        let effectiveMinWidth = min(minSize.width, initial.width)
        let effectiveMinHeight = min(minSize.height, initial.height)

        switch anchor.horizontal {
        case .right:
            width = max(effectiveMinWidth, initial.width + delta.width)
        case .left:
            let proposedWidth = max(effectiveMinWidth, initial.width - delta.width)
            minX = initial.maxX - proposedWidth
            width = proposedWidth
        case .none:
            break
        }

        switch anchor.vertical {
        case .bottom:
            height = max(effectiveMinHeight, initial.height + delta.height)
        case .top:
            let proposedHeight = max(effectiveMinHeight, initial.height - delta.height)
            minY = initial.maxY - proposedHeight
            height = proposedHeight
        case .none:
            break
        }

        return CGRect(x: minX, y: minY, width: width, height: height)
    }
}
