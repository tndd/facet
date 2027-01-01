import AppKit
import SwiftUI

enum ActionSymbol: Sendable, Equatable {
    case system(String)
    case mug(filled: Bool)

    @ViewBuilder
    func view(size: CGFloat, mugSize: CGFloat? = nil) -> some View {
        switch self {
        case .system(let name):
            Image(systemName: name)
                .font(.system(size: size, weight: .semibold))
        case .mug(let filled):
            Image(nsImage: Self.mugImage(filled: filled, color: .black))
                .renderingMode(.template)
                .resizable()
                .frame(width: mugSize ?? size, height: mugSize ?? size)
        }
    }

    // AppKit と SwiftUI で同じ 20 × 20 の座標系を使う。原点は左下。
    static func mugImage(filled: Bool, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            color.setStroke()
            color.setFill()
            let cup = NSBezierPath()
            cup.move(to: .init(x: 1.5, y: 15))
            cup.line(to: .init(x: 15, y: 15))
            cup.line(to: .init(x: 15, y: 10))
            cup.curve(to: .init(x: 9.8, y: 4.9), controlPoint1: .init(x: 15, y: 7), controlPoint2: .init(x: 13, y: 4.9))
            cup.line(to: .init(x: 6.7, y: 4.9))
            cup.curve(to: .init(x: 1.5, y: 10), controlPoint1: .init(x: 3.5, y: 4.9), controlPoint2: .init(x: 1.5, y: 7))
            cup.close()
            cup.lineWidth = 1.8
            cup.lineJoinStyle = .round
            cup.stroke()
            if filled { cup.fill() }

            let handle = NSBezierPath()
            handle.move(to: .init(x: 15, y: 14))
            handle.curve(to: .init(x: 15, y: 8.5), controlPoint1: .init(x: 20.4, y: 14.7), controlPoint2: .init(x: 20.4, y: 8))
            handle.lineWidth = 1.9
            handle.stroke()

            return true
        }
    }
}
