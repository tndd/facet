import AppKit

/// 高さを、すばやく動き出して行き過ぎずに止まるばねの動きで変える。
/// 途中で行き先が変わっても、そのときの速さを引き継ぐ。
@MainActor
final class HeightMotion: NSObject {
    /// 大きいほど速い。28 で半分まで約 0.06 秒、ほぼ止まるまで約 0.24 秒。
    nonisolated static let stiffness: Double = 28

    private weak var view: NSView?
    private let onChange: (CGFloat) -> Void
    private var link: CADisplayLink?
    private var target: Double = 0
    private var offset: Double = 0
    private var velocity: Double = 0
    private var startedAt: Double = 0

    init(view: NSView, onChange: @escaping (CGFloat) -> Void) {
        self.view = view
        self.onChange = onChange
    }

    func move(from current: CGFloat, to next: CGFloat) {
        if link != nil {
            guard Double(next) != target else { return }
            velocity = state(at: CACurrentMediaTime() - startedAt).velocity
        } else {
            guard next != current else { return }
            velocity = 0
        }
        // 画面に出ていない間は更新の通知が来ないので、動かさずに合わせる。
        guard let view, let window = view.window, window.isVisible, window.screen != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish(at: next)
            return
        }
        target = Double(next)
        offset = Double(current) - target
        startedAt = CACurrentMediaTime()
        guard link == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// 臨界減衰のばね。
    private func state(at time: Double) -> (offset: Double, velocity: Double) {
        let k = Self.stiffness, c = velocity + k * offset, decay = exp(-k * time)
        return ((offset + c * time) * decay, (velocity - k * c * time) * decay)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard view?.window?.isVisible == true else { return finish(at: CGFloat(target)) }
        // 次に画面へ出る時刻の位置を描く。
        let now = state(at: max(0, link.targetTimestamp - startedAt))
        if abs(now.offset) < 0.4 && abs(now.velocity) < 20 { return finish(at: CGFloat(target)) }
        onChange(CGFloat(((target + now.offset) * 2).rounded() / 2))
    }

    private func finish(at height: CGFloat) {
        link?.invalidate()
        link = nil
        onChange(height)
    }
}
