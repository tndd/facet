import AppKit

class FlippedNSView: NSView {
    override var isFlipped: Bool { true }
}

final class CardSurfaceView: FlippedNSView {
    var isClickable = false { didSet { window?.invalidateCursorRects(for: self) } }
    var onClick: (() -> Void)?

    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    // 自前で描いているため、VoiceOver にはボタンとして見せる。
    override func isAccessibilityElement() -> Bool { isClickable }
    override func accessibilityRole() -> NSAccessibility.Role? { isClickable ? .button : super.accessibilityRole() }
    override func accessibilityPerformPress() -> Bool {
        guard isClickable, let onClick else { return false }
        onClick()
        return true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isClickable
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isClickable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard isClickable else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if isClickable { isHovered = true }
    }
    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
    }
    override func mouseDown(with event: NSEvent) {
        guard isClickable else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
    }
    override func mouseUp(with event: NSEvent) {
        guard isClickable else {
            super.mouseUp(with: event)
            return
        }
        let wasPressed = isPressed
        isPressed = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if wasPressed && inside {
            onClick?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        let fill: NSColor = dark
            ? NSColor(calibratedWhite: isHovered ? 0.16 : 0.13, alpha: 0.94)
            : NSColor.white.withAlphaComponent(isHovered ? 0.98 : 0.92)
        fill.setFill()
        path.fill()

        let stroke: NSColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.45)
            : (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08))
        stroke.setStroke()
        path.lineWidth = isHovered ? 0.9 : 0.5
        path.stroke()
    }
}

/// Control Center–style tinted button for the popover footer.
final class ControlCenterPillButton: FlippedNSView {
    var title: String = "" { didSet { needsDisplay = true } }
    var symbol: ActionSymbol = .mug(filled: false) { didSet { needsDisplay = true } }
    var isActive: Bool = false { didSet { needsDisplay = true } }
    private let activeTint = NSColor.facetAntiSleepActive
    var onClick: (() -> Void)?

    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    /// 設定すると、オン・オフの状態も読み上げる。
    var isToggle = false

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { isToggle ? .checkBox : .button }
    override func accessibilityLabel() -> String? { accessibilityName ?? title }
    override func accessibilityValue() -> Any? { isToggle ? NSNumber(value: isActive) : nil }
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }
    /// 見た目の文言に状態が含まれるときの、読み上げ用の名前。
    var accessibilityName: String?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if wasPressed && inside { onClick?() }
    }

    private var cachedSymbolKey: String = ""
    private var cachedSymbolImage: NSImage?

    private func resolvedSymbolImage(fg: NSColor, dark: Bool) -> NSImage? {
        let key = "\(symbol)|\(isActive)|\(dark)"
        if key == cachedSymbolKey { return cachedSymbolImage }
        let img: NSImage?
        switch symbol {
        case .system(let name):
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [fg]))
            img = NSImage(systemSymbolName: name, accessibilityDescription: title)?.withSymbolConfiguration(config)
        case .mug(let filled):
            img = ActionSymbol.mugImage(filled: filled, color: fg)
        }
        cachedSymbolKey = key
        cachedSymbolImage = img
        return img
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // 下のカードと角丸をそろえる。
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)

        // ライトでは半透明の黒だと下の白いカードより沈むため、白い面に輪郭と影を付けて浮かせる。
        let raised = !dark && !isActive
        let bg: NSColor
        if isActive {
            bg = activeTint.blended(withFraction: isPressed ? 0.18 : (isHovered ? 0.08 : 0), of: .black) ?? activeTint
        } else if dark {
            bg = NSColor.white.withAlphaComponent(isPressed ? 0.18 : (isHovered ? 0.13 : 0.08))
        } else {
            bg = NSColor(white: isPressed ? 0.88 : (isHovered ? 0.95 : 1), alpha: 1)
        }
        NSGraphicsContext.saveGraphicsState()
        if raised && !isPressed {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
        }
        bg.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        let border: NSColor = isActive
            ? activeTint.withAlphaComponent(0.45)
            : (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.20))
        border.setStroke()
        path.lineWidth = 0.6
        path.stroke()

        let fg: NSColor = isActive ? .black : .labelColor
        let img = resolvedSymbolImage(fg: fg, dark: dark)

        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let titleAttr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let textSize = (title as NSString).size(withAttributes: titleAttr)
        let iconW: CGFloat = img == nil ? 0 : 16
        let gap: CGFloat = img != nil ? 5 : 0
        let totalW = iconW + gap + textSize.width
        let startX = max(8, (bounds.width - totalW) / 2)

        if let img {
            let scale = min(iconW / img.size.width, iconW / img.size.height)
            let size = NSSize(width: img.size.width * scale, height: img.size.height * scale)
            let iconRect = NSRect(
                x: startX + (iconW - size.width) / 2,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            img.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let textRect = NSRect(
            x: startX + iconW + gap,
            y: (bounds.height - textSize.height) / 2 - 0.5,
            width: bounds.width - (startX + iconW + gap) - 6,
            height: textSize.height + 2
        )
        (title as NSString).draw(in: textRect, withAttributes: titleAttr)
    }
}
