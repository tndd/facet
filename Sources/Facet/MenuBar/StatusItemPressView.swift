import AppKit

/// 通常の左クリックだけを受け取り、標準の背景ハイライトを出さずにボタンを沈める。
/// メニュー、⌘ドラッグ、アクセシビリティ操作は元のボタンに任せる。
@MainActor final class StatusItemPressView: NSView {
    private var pressed = false
    private let animationKey = "facetPress"

    init(button: NSStatusBarButton) {
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        button.addSubview(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func handles(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .leftMouseDown && modifiers.intersection([.control, .command]).isEmpty
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, Self.handles(event.type, modifiers: event.modifierFlags),
              let button = superview as? NSStatusBarButton, button.isEnabled, button.menu == nil else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        setPressed(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        setPressed(false)
        guard bounds.contains(convert(event.locationInWindow, from: nil)),
              let button = superview as? NSStatusBarButton, button.isEnabled else { return }
        button.sendAction(button.action, to: button.target)
    }

    private func setPressed(_ down: Bool) {
        guard down != pressed else { return }
        pressed = down
        guard let layer = superview?.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animation = CAKeyframeAnimation(keyPath: reduced ? "opacity" : "transform")
        let current = layer.presentation() ?? layer
        let quickRelease: Bool
        if reduced {
            quickRelease = !down && current.opacity > 0.8
            animation.values = quickRelease ? [current.opacity, 0.65, 1] : [current.opacity, down ? 0.65 : 1]
        } else {
            // ボタンの当たり判定は動かさず、中央を基準に縮めて1pt下げる。
            var inset = CATransform3DMakeScale(0.955, 0.955, 1)
            inset.m41 = (0.5 - layer.anchorPoint.x) * bounds.width * (1 - inset.m11)
            inset.m42 = (0.5 - layer.anchorPoint.y) * bounds.height * (1 - inset.m22)
                + (layer.superlayer?.isGeometryFlipped == true ? 1 : -1)
            let from = NSValue(caTransform3D: current.transform)
            let small = NSValue(caTransform3D: inset)
            let normal = NSValue(caTransform3D: CATransform3DIdentity)
            quickRelease = !down && current.transform.m11 > 0.98
            animation.values = quickRelease ? [from, small, normal] : [from, down ? small : normal]
        }
        // 最初の描画より早く離した場合も、クリック処理を待たせず沈み込みを見せる。
        if quickRelease { animation.keyTimes = [0, 0.25, 1] }
        animation.duration = down ? 0.06 : (quickRelease ? 0.15 : 0.11)
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = !down
        layer.add(animation, forKey: animationKey)
    }
}
