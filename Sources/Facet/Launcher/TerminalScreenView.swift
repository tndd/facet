import AppKit
import FacetCore
import SwiftUI

// MARK: - Shared Terminal Color Palette (Dark & Light Adaptive, Cached)

enum TerminalColorPalette {
    // Modern Warp-inspired ANSI 16 colors for dark & light surfaces
    private static let darkANSI16: [(CGFloat, CGFloat, CGFloat)] = [
        (0.18, 0.20, 0.24), // 0 black
        (0.95, 0.42, 0.45), // 1 red
        (0.45, 0.85, 0.56), // 2 green
        (0.95, 0.78, 0.40), // 3 yellow
        (0.44, 0.70, 0.98), // 4 blue
        (0.80, 0.58, 0.96), // 5 magenta
        (0.38, 0.84, 0.86), // 6 cyan
        (0.84, 0.87, 0.91), // 7 white
        (0.46, 0.50, 0.58), // 8 bright black
        (1.00, 0.54, 0.56), // 9 bright red
        (0.58, 0.92, 0.66), // 10 bright green
        (0.99, 0.86, 0.54), // 11 bright yellow
        (0.58, 0.79, 1.00), // 12 bright blue
        (0.87, 0.69, 1.00), // 13 bright magenta
        (0.52, 0.92, 0.94), // 14 bright cyan
        (0.97, 0.98, 1.00)  // 15 bright white
    ]

    private static let lightANSI16: [(CGFloat, CGFloat, CGFloat)] = [
        (0.14, 0.16, 0.20), // 0 black
        (0.78, 0.18, 0.22), // 1 red
        (0.12, 0.56, 0.26), // 2 green
        (0.68, 0.46, 0.04), // 3 yellow
        (0.12, 0.40, 0.80), // 4 blue
        (0.56, 0.22, 0.74), // 5 magenta
        (0.06, 0.52, 0.58), // 6 cyan
        (0.44, 0.47, 0.52), // 7 white
        (0.42, 0.46, 0.52), // 8 bright black
        (0.88, 0.24, 0.28), // 9 bright red
        (0.16, 0.64, 0.32), // 10 bright green
        (0.76, 0.52, 0.06), // 11 bright yellow
        (0.18, 0.48, 0.88), // 12 bright blue
        (0.66, 0.28, 0.84), // 13 bright magenta
        (0.08, 0.60, 0.66), // 14 bright cyan
        (0.22, 0.25, 0.30)  // 15 bright white
    ]

    private static let darkDefaultForegroundColor = NSColor(srgbRed: 0.91, green: 0.93, blue: 0.96, alpha: 1.0)
    private static let lightDefaultForegroundColor = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 1.0)
    private static let darkDefaultBackgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
    private static let lightDefaultBackgroundColor = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)

    private static let darkANSI256Table: [NSColor] = buildANSI256Table(isDark: true)
    private static let lightANSI256Table: [NSColor] = buildANSI256Table(isDark: false)

    struct FontSet {
        let regular: NSFont
        let bold: NSFont
        let italic: NSFont
        let boldItalic: NSFont
        let regularUsesSyntheticOblique: Bool
        let boldUsesSyntheticOblique: Bool

        init(size: CGFloat) {
            let reg = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let bld = NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            let regIt = NSFontManager.shared.convert(reg, toHaveTrait: .italicFontMask)
            let bldIt = NSFontManager.shared.convert(bld, toHaveTrait: .italicFontMask)
            self.regular = reg
            self.bold = bld
            self.italic = regIt
            self.boldItalic = bldIt
            self.regularUsesSyntheticOblique = !NSFontManager.shared.traits(of: regIt).contains(.italicFontMask)
            self.boldUsesSyntheticOblique = !NSFontManager.shared.traits(of: bldIt).contains(.italicFontMask)
        }

        func font(bold isBold: Bool, italic isItalic: Bool) -> (font: NSFont, syntheticOblique: Bool) {
            switch (isBold, isItalic) {
            case (false, false): return (regular, false)
            case (true, false):  return (bold, false)
            case (false, true):  return (italic, regularUsesSyntheticOblique)
            case (true, true):   return (boldItalic, boldUsesSyntheticOblique)
            }
        }
    }

    static func defaultForeground(isDark: Bool) -> NSColor {
        isDark ? darkDefaultForegroundColor : lightDefaultForegroundColor
    }

    static func defaultBackground(isDark: Bool) -> NSColor {
        isDark ? darkDefaultBackgroundColor : lightDefaultBackgroundColor
    }

    static func nsColor(for color: TerminalColor, isDark: Bool, isForeground: Bool) -> NSColor {
        switch color {
        case .defaultForeground:
            return defaultForeground(isDark: isDark)
        case .defaultBackground:
            return defaultBackground(isDark: isDark)
        case .ansi(let idx):
            return isDark ? darkANSI256Table[Int(idx)] : lightANSI256Table[Int(idx)]
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        }
    }

    private static func buildANSI256Table(isDark: Bool) -> [NSColor] {
        let base16 = isDark ? darkANSI16 : lightANSI16
        let levels: [CGFloat] = [0.0, 95.0 / 255.0, 135.0 / 255.0, 175.0 / 255.0, 215.0 / 255.0, 1.0]
        var table: [NSColor] = []
        table.reserveCapacity(256)
        for idx in 0..<256 {
            if idx < 16 {
                let (r, g, b) = base16[idx]
                table.append(NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
            } else if idx < 232 {
                let n = idx - 16
                let ri = n / 36
                let gi = (n % 36) / 6
                let bi = n % 6
                table.append(NSColor(srgbRed: levels[ri], green: levels[gi], blue: levels[bi], alpha: 1.0))
            } else {
                let gray = CGFloat(8 + (idx - 232) * 10) / 255.0
                table.append(NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1.0))
            }
        }
        return table
    }

    static func attributes(
        for style: TerminalStyle,
        fonts: FontSet,
        isDark: Bool,
        includeBackground: Bool = true
    ) -> [NSAttributedString.Key: Any] {
        var fg = nsColor(for: style.foreground, isDark: isDark, isForeground: true)
        var bg: NSColor? = (style.background == .defaultBackground)
            ? nil
            : nsColor(for: style.background, isDark: isDark, isForeground: false)

        if style.inverse {
            let resolvedBg = bg ?? defaultBackground(isDark: isDark)
            bg = fg
            fg = resolvedBg
        }
        if style.dim {
            fg = fg.withAlphaComponent(0.62)
        }
        if style.hidden {
            fg = .clear
        }

        let resolvedFont = fonts.font(bold: style.bold, italic: style.italic)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont.font,
            .foregroundColor: fg
        ]
        if resolvedFont.syntheticOblique {
            attrs[.obliqueness] = NSNumber(value: 0.18)
        }
        if includeBackground, let bg {
            attrs[.backgroundColor] = bg
        }
        if style.underline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if style.strikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private static var fontSetCache: [Int: FontSet] = [:]

    private static func cachedFontSet(size: CGFloat) -> FontSet {
        let key = Int((size * 4).rounded())
        if let cached = fontSetCache[key] { return cached }
        let built = FontSet(size: size)
        if fontSetCache.count >= 16 { fontSetCache.removeAll() }
        fontSetCache[key] = built
        return built
    }

    /// Builds an `NSAttributedString` directly for `NSTextView`, caching per-`TerminalStyle` attribute dictionaries
    /// and batching edits inside `beginEditing()`/`endEditing()` to avoid O(S^2) SwiftUI `Text(AttributedString)` stalls.
    static func nsAttributedString(for lines: [[TerminalStyledSpan]], fontSize: CGFloat, isDark: Bool) -> NSAttributedString {
        let fonts = cachedFontSet(size: fontSize)
        let mutable = NSMutableAttributedString()
        var styleCache: [TerminalStyle: [NSAttributedString.Key: Any]] = [:]
        styleCache.reserveCapacity(16)
        let newlineAttr = NSAttributedString(string: "\n", attributes: [.font: fonts.regular])

        mutable.beginEditing()
        for (lineIdx, spans) in lines.enumerated() {
            for span in spans {
                let attrs: [NSAttributedString.Key: Any]
                if let cached = styleCache[span.style] {
                    attrs = cached
                } else {
                    let built = attributes(for: span.style, fonts: fonts, isDark: isDark, includeBackground: true)
                    styleCache[span.style] = built
                    attrs = built
                }
                mutable.append(NSAttributedString(string: span.text, attributes: attrs))
            }
            if lineIdx + 1 < lines.count {
                mutable.append(newlineAttr)
            }
        }
        mutable.endEditing()
        return mutable
    }

    static func attributedString(for lines: [[TerminalStyledSpan]], fontSize: CGFloat, isDark: Bool) -> AttributedString {
        AttributedString(nsAttributedString(for: lines, fontSize: fontSize, isDark: isDark))
    }
}

// MARK: - Fast Native AppKit Output Renderer for Warp-Style Command Blocks

/// High-performance, read-only, selectable `NSTextView` bridge that renders `NSAttributedString` directly.
/// Eliminates the super-linear O(S^2) layout/draw bottleneck of SwiftUI's `Text(AttributedString)` on heavily colored output (`eza`/`la`, `rg`, `git diff`).
struct TerminalBlockOutputView: NSViewRepresentable {
    let lines: [[TerminalStyledSpan]]
    let revision: UInt64
    let fontSize: CGFloat
    let isDark: Bool

    final class Coordinator {
        var lastRevision: UInt64 = .max
        var lastFontSize: CGFloat = -1
        var lastIsDark: Bool?
        var cachedWidth: CGFloat = -1
        var cachedHeight: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> TerminalOutputNSTextView {
        let textView = TerminalOutputNSTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = false
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        applyContentIfNeeded(to: textView, coordinator: context.coordinator)
        return textView
    }

    func updateNSView(_ nsView: TerminalOutputNSTextView, context: Context) {
        applyContentIfNeeded(to: nsView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalOutputNSTextView, context: Context) -> CGSize? {
        let proposedWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 20 {
            proposedWidth = floor(w)
        } else if nsView.bounds.width > 20 {
            proposedWidth = floor(nsView.bounds.width)
        } else {
            proposedWidth = 680
        }

        let coordinator = context.coordinator
        applyContentIfNeeded(to: nsView, coordinator: coordinator)

        if abs(coordinator.cachedWidth - proposedWidth) < 0.5 && coordinator.cachedHeight > 0 {
            return CGSize(width: proposedWidth, height: coordinator.cachedHeight)
        }

        guard let container = nsView.textContainer, let layoutManager = nsView.layoutManager else {
            return CGSize(width: proposedWidth, height: 18)
        }
        if abs(container.containerSize.width - proposedWidth) >= 0.5 {
            container.containerSize = NSSize(width: proposedWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let height = max(ceil(fontSize + 4), ceil(used.height))
        coordinator.cachedWidth = proposedWidth
        coordinator.cachedHeight = height
        return CGSize(width: proposedWidth, height: height)
    }

    private func applyContentIfNeeded(to textView: TerminalOutputNSTextView, coordinator: Coordinator) {
        if coordinator.lastRevision == revision
            && abs(coordinator.lastFontSize - fontSize) < 0.01
            && coordinator.lastIsDark == isDark {
            return
        }
        coordinator.lastRevision = revision
        coordinator.lastFontSize = fontSize
        coordinator.lastIsDark = isDark
        coordinator.cachedWidth = -1
        coordinator.cachedHeight = 0

        let attributed = TerminalColorPalette.nsAttributedString(for: lines, fontSize: fontSize, isDark: isDark)
        textView.textStorage?.setAttributedString(attributed)
    }
}

final class TerminalOutputNSTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let container = textContainer, newSize.width > 20, abs(container.containerSize.width - newSize.width) >= 0.5 {
            container.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Never trap scroll wheel inside non-scrolling block output; forward to enclosing SwiftUI ScrollView
        nextResponder?.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Read-only block output should not beep on stray keypresses
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods == .command {
            super.keyDown(with: event)
        }
    }
}

// MARK: - SwiftUI Bridge for Native Fullscreen Terminal Canvas (vim / less / top / TUI)

struct TerminalScreenView: NSViewRepresentable {
    @ObservedObject var session: TerminalSession
    let fontSize: CGFloat
    let isDark: Bool

    func makeNSView(context: Context) -> TerminalScreenNSView {
        let view = TerminalScreenNSView(session: session, fontSize: fontSize, isDark: isDark)
        return view
    }

    func updateNSView(_ nsView: TerminalScreenNSView, context: Context) {
        nsView.session = session
        nsView.updateAppearance(fontSize: fontSize, isDark: isDark)
        nsView.refreshFromSession(revision: session.screenRevision)
    }
}

// MARK: - Native AppKit Grid Renderer & Keyboard/IME Handler

final class TerminalScreenNSView: NSView, NSTextInputClient {
    weak var session: TerminalSession?

    private var fontSize: CGFloat
    private var isDark: Bool
    private var fontSet: TerminalColorPalette.FontSet
    private var cachedTextAttributes: [TerminalStyle: [NSAttributedString.Key: Any]] = [:]
    private var cellWidth: CGFloat = 8
    private var cellHeight: CGFloat = 17
    private let paddingX: CGFloat = 10
    private let paddingY: CGFloat = 8

    private var lastRevision: UInt64 = 0
    private var lastReportedCols: Int = 0
    private var lastReportedRows: Int = 0
    private var pendingScrollDelta: CGFloat = 0

    // NSTextInputClient marked text state (supports Japanese IME inside vim/TUI!)
    private var markedString: String = ""
    private var markedSelectedRange: NSRange = NSRange(location: 0, length: 0)
    private var didInsertTextInKeyDown = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(session: TerminalSession, fontSize: CGFloat, isDark: Bool) {
        self.session = session
        self.fontSize = fontSize
        self.isDark = isDark
        self.fontSet = TerminalColorPalette.FontSet(size: fontSize)
        super.init(frame: .zero)
        recomputeCellMetrics()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window.isVisible else { return }
                window.makeFirstResponder(self)
                self.notifyGridSizeIfChanged()
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        notifyGridSizeIfChanged()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        notifyGridSizeIfChanged()
    }

    func updateAppearance(fontSize: CGFloat, isDark: Bool) {
        var changed = false
        if abs(self.fontSize - fontSize) > 0.25 {
            self.fontSize = fontSize
            self.fontSet = TerminalColorPalette.FontSet(size: fontSize)
            self.cachedTextAttributes.removeAll(keepingCapacity: true)
            recomputeCellMetrics()
            notifyGridSizeIfChanged()
            changed = true
        }
        if self.isDark != isDark {
            self.isDark = isDark
            self.cachedTextAttributes.removeAll(keepingCapacity: true)
            session?.updateAppearance(isDark: isDark)
            changed = true
        }
        if changed {
            needsDisplay = true
        }
    }

    func refreshFromSession(revision: UInt64) {
        if revision != lastRevision {
            lastRevision = revision
            needsDisplay = true
        }
    }

    private func recomputeCellMetrics() {
        let regularFont = fontSet.regular
        let sample = NSAttributedString(string: "M", attributes: [.font: regularFont])
        let size = sample.size()
        cellWidth = max(6.0, ceil(size.width * 10) / 10)
        cellHeight = max(12.0, ceil(regularFont.ascender - regularFont.descender + regularFont.leading + 2.0))
    }

    private func notifyGridSizeIfChanged() {
        let usableW = max(0, bounds.width - paddingX * 2)
        let usableH = max(0, bounds.height - paddingY * 2)
        guard usableW > cellWidth * 10, usableH > cellHeight * 4 else { return }

        let cols = max(20, Int(floor(usableW / cellWidth)))
        let rows = max(6, Int(floor(usableH / cellHeight)))
        guard cols != lastReportedCols || rows != lastReportedRows else { return }
        lastReportedCols = cols
        lastReportedRows = rows
        // Dispatch asynchronously so resizing during AppKit layout never publishes @Published screenRevision mid-view-update.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.session?.resize(cols: cols, rows: rows)
            self.needsDisplay = true
        }
    }

    // MARK: - Drawing

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // Clear dirty region cleanly with `.copy` so previous frames leave zero ghosting over the glass backdrop
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)

        guard let session else { return }
        let snap = session.emulator.snapshot()

        // Expand firstRow by 1 so descenders extending 1px below row boundaries are redrawn cleanly.
        let firstRow = max(0, Int(floor((dirtyRect.minY - paddingY) / cellHeight)) - 1)
        let lastRow = min(snap.rows - 1, Int(ceil((dirtyRect.maxY - paddingY) / cellHeight)))
        guard firstRow <= lastRow else { return }

        for r in firstRow...lastRow {
            let rowCells = snap.grid[r]
            let y = paddingY + CGFloat(r) * cellHeight

            // Pass 1: cell background rectangles
            var c = 0
            while c < snap.cols {
                let cell = rowCells[c]
                if cell.width == 0 {
                    c += 1
                    continue
                }
                let spanCols = Int(max(1, cell.width))
                if let bgColor = resolvedBackgroundColor(for: cell.style) {
                    let rect = NSRect(
                        x: paddingX + CGFloat(c) * cellWidth,
                        y: y,
                        width: CGFloat(spanCols) * cellWidth + 0.5,
                        height: cellHeight
                    )
                    bgColor.setFill()
                    rect.fill()
                }
                c += spanCols
            }

            // Pass 2: text glyphs (batch contiguous ASCII with matching style, draw wide/non-ASCII at exact column x)
            c = 0
            while c < snap.cols {
                let cell = rowCells[c]
                if cell.width == 0 {
                    c += 1
                    continue
                }
                if cell.character == " " && !cell.style.underline && !cell.style.strikethrough {
                    c += Int(max(1, cell.width))
                    continue
                }
                if cell.style.hidden {
                    c += Int(max(1, cell.width))
                    continue
                }

                let startCol = c
                let style = cell.style
                if cell.width == 1 && cell.character.isASCII {
                    var run = String(cell.character)
                    c += 1
                    while c < snap.cols {
                        let next = rowCells[c]
                        if next.width == 1 && next.character.isASCII && next.style == style {
                            run.append(next.character)
                            c += 1
                        } else {
                            break
                        }
                    }
                    let attrs = textAttributes(for: style)
                    let origin = NSPoint(x: paddingX + CGFloat(startCol) * cellWidth, y: y + 1)
                    (run as NSString).draw(at: origin, withAttributes: attrs)
                } else {
                    let attrs = textAttributes(for: style)
                    let origin = NSPoint(x: paddingX + CGFloat(startCol) * cellWidth, y: y + 1)
                    (String(cell.character) as NSString).draw(at: origin, withAttributes: attrs)
                    c += Int(max(1, cell.width))
                }
            }
        }

        // Pass 3: Cursor
        if snap.cursorVisible && snap.cursorRow >= 0 && snap.cursorRow < snap.rows
            && snap.cursorCol >= 0 && snap.cursorCol < snap.cols {
            let cursorCell = snap.grid[snap.cursorRow][snap.cursorCol]
            let cursorSpan: CGFloat = cursorCell.width == 2 ? 2.0 : 1.0
            let cursorRect = NSRect(
                x: paddingX + CGFloat(snap.cursorCol) * cellWidth,
                y: paddingY + CGFloat(snap.cursorRow) * cellHeight,
                width: cellWidth * cursorSpan,
                height: cellHeight
            )
            NSColor.controlAccentColor.withAlphaComponent(0.75).setFill()
            cursorRect.fill()

            if cursorCell.character != " " && !cursorCell.style.hidden {
                var attrs = textAttributes(for: cursorCell.style)
                attrs[.foregroundColor] = NSColor.white
                (String(cursorCell.character) as NSString).draw(
                    at: NSPoint(x: cursorRect.minX, y: cursorRect.minY + 1),
                    withAttributes: attrs
                )
            }
        }

        // Pass 4: Japanese IME marked-text inline preview at cursor
        if !markedString.isEmpty {
            let x = paddingX + CGFloat(min(snap.cursorCol, max(0, snap.cols - 1))) * cellWidth
            let y = paddingY + CGFloat(min(snap.cursorRow, max(0, snap.rows - 1))) * cellHeight
            let attrs: [NSAttributedString.Key: Any] = [
                .font: fontSet.regular,
                .foregroundColor: TerminalColorPalette.defaultForeground(isDark: isDark),
                .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.28),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            (markedString as NSString).draw(at: NSPoint(x: x, y: y + 1), withAttributes: attrs)
        }
    }

    private func resolvedBackgroundColor(for style: TerminalStyle) -> NSColor? {
        if style.inverse {
            return TerminalColorPalette.nsColor(for: style.foreground, isDark: isDark, isForeground: true)
        }
        guard style.background != .defaultBackground else { return nil }
        return TerminalColorPalette.nsColor(for: style.background, isDark: isDark, isForeground: false)
    }

    private func textAttributes(for style: TerminalStyle) -> [NSAttributedString.Key: Any] {
        if let cached = cachedTextAttributes[style] {
            return cached
        }
        if cachedTextAttributes.count >= 512 {
            cachedTextAttributes.removeAll(keepingCapacity: true)
        }
        let built = TerminalColorPalette.attributes(for: style, fonts: fontSet, isDark: isDark, includeBackground: false)
        cachedTextAttributes[style] = built
        return built
    }

    // MARK: - Mouse & Scroll Input

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended || event.momentumPhase == .cancelled {
            pendingScrollDelta = 0
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
        pendingScrollDelta += delta
        let stepThreshold: CGFloat = 18
        let appCursor = session.emulator.applicationCursorKeys
        while pendingScrollDelta >= stepThreshold {
            session.sendRawInput(appCursor ? "\u{1B}OA" : "\u{1B}[A")
            pendingScrollDelta -= stepThreshold
        }
        while pendingScrollDelta <= -stepThreshold {
            session.sendRawInput(appCursor ? "\u{1B}OB" : "\u{1B}[B")
            pendingScrollDelta += stepThreshold
        }
    }

    // MARK: - Keyboard Input (Full VT100/xterm + IME)

    override func keyDown(with event: NSEvent) {
        guard let session else { return }

        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

        // Cmd+V pastes into PTY
        if mods == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "v" || event.keyCode == 9 {
                if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
                    session.sendPaste(str)
                }
                return
            }
            if key == "c" || event.keyCode == 8 {
                let text = plainScreenText(from: session.emulator.snapshot())
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                return
            }
            super.keyDown(with: event)
            return
        }

        // If IME has active composition, let IME handle keys first
        if hasMarkedText() {
            didInsertTextInKeyDown = false
            interpretKeyEvents([event])
            return
        }

        // Control key combinations (Ctrl+A..Z, Ctrl+[, Ctrl+\, Ctrl+], Ctrl+Space)
        if mods.contains(.control) && !mods.contains(.command) {
            if let ctrlByte = Self.controlByte(for: event) {
                session.sendControl(ctrlByte)
                return
            }
        }

        // Special non-character keys (Esc, Enter, Arrows, Tab, Backspace, Delete, Home/End, PgUp/PgDn, F-keys)
        if let seq = Self.specialKeySequence(for: event, applicationCursorKeys: session.emulator.applicationCursorKeys) {
            session.sendRawInput(seq)
            return
        }

        // Option+key -> ESC prefix for terminal meta shortcuts
        if mods == .option, let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            session.sendRawInput("\u{1B}" + chars)
            return
        }

        // Standard printable text (goes through IME / NSTextInputClient so Japanese works cleanly in vim)
        didInsertTextInKeyDown = false
        interpretKeyEvents([event])
        if !didInsertTextInKeyDown && !hasMarkedText(), let chars = event.characters, !chars.isEmpty {
            session.sendRawInput(chars)
        }
    }

    private func plainScreenText(from snap: TerminalScreenSnapshot) -> String {
        snap.grid.map { row in
            var s = ""
            for cell in row where cell.width != 0 {
                s.append(cell.character)
            }
            return s.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }

    private static func controlByte(for event: NSEvent) -> UInt8? {
        guard let raw = event.charactersIgnoringModifiers, let first = raw.unicodeScalars.first else {
            return nil
        }
        let v = first.value
        if v == 0x20 { return 0x00 } // Ctrl+Space
        if v >= 0x61 && v <= 0x7A { return UInt8(v - 0x60) } // a..z -> 1..26
        if v >= 0x41 && v <= 0x5A { return UInt8(v - 0x40) } // A..Z -> 1..26
        switch v {
        case 0x5B: return 0x1B // Ctrl+[
        case 0x5C: return 0x1C // Ctrl+\
        case 0x5D: return 0x1D // Ctrl+]
        case 0x5E, 0x36: return 0x1E // Ctrl+^
        case 0x5F, 0x2D: return 0x1F // Ctrl+_
        default: return nil
        }
    }

    private static func specialKeySequence(for event: NSEvent, applicationCursorKeys: Bool) -> String? {
        let mods = event.modifierFlags.intersection([.shift, .option, .control])
        let xtermMod = xtermModifierParameter(mods)

        switch event.keyCode {
        case 53: return "\u{1B}"                 // Escape
        case 36, 76: return "\r"                 // Return / Keypad Enter
        case 51: return "\u{7F}"                 // Backspace
        case 48: return mods == .shift ? "\u{1B}[Z" : "\t" // Tab / Shift+Tab
        case 117: return xtermMod > 1 ? "\u{1B}[3;\(xtermMod)~" : "\u{1B}[3~" // Forward Delete
        case 126: // Up
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)A" }
            return applicationCursorKeys ? "\u{1B}OA" : "\u{1B}[A"
        case 125: // Down
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)B" }
            return applicationCursorKeys ? "\u{1B}OB" : "\u{1B}[B"
        case 124: // Right
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)C" }
            return applicationCursorKeys ? "\u{1B}OC" : "\u{1B}[C"
        case 123: // Left
            if xtermMod > 1 { return "\u{1B}[1;\(xtermMod)D" }
            return applicationCursorKeys ? "\u{1B}OD" : "\u{1B}[D"
        case 115: return xtermMod > 1 ? "\u{1B}[1;\(xtermMod)H" : "\u{1B}[H" // Home
        case 119: return xtermMod > 1 ? "\u{1B}[1;\(xtermMod)F" : "\u{1B}[F" // End
        case 116: return xtermMod > 1 ? "\u{1B}[5;\(xtermMod)~" : "\u{1B}[5~" // Page Up
        case 121: return xtermMod > 1 ? "\u{1B}[6;\(xtermMod)~" : "\u{1B}[6~" // Page Down
        case 122: return "\u{1B}OP"   // F1
        case 120: return "\u{1B}OQ"   // F2
        case 99:  return "\u{1B}OR"   // F3
        case 118: return "\u{1B}OS"   // F4
        case 96:  return "\u{1B}[15~" // F5
        case 97:  return "\u{1B}[17~" // F6
        case 98:  return "\u{1B}[18~" // F7
        case 100: return "\u{1B}[19~" // F8
        case 101: return "\u{1B}[20~" // F9
        case 109: return "\u{1B}[21~" // F10
        case 103: return "\u{1B}[23~" // F11
        case 111: return "\u{1B}[24~" // F12
        default:
            return nil
        }
    }

    private static func xtermModifierParameter(_ mods: NSEvent.ModifierFlags) -> Int {
        var code = 1
        if mods.contains(.shift) { code += 1 }
        if mods.contains(.option) { code += 2 }
        if mods.contains(.control) { code += 4 }
        return code
    }

    // MARK: - NSTextInputClient (Japanese IME inside Fullscreen TUI)

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        if let s = string as? String {
            text = s
        } else if let attr = string as? NSAttributedString {
            text = attr.string
        } else {
            return
        }
        markedString = ""
        markedSelectedRange = NSRange(location: 0, length: 0)
        didInsertTextInKeyDown = true
        if !text.isEmpty {
            session?.sendRawInput(text)
        }
        needsDisplay = true
    }

    override func doCommand(by selector: Selector) {
        // Handled explicitly in keyDown; avoid NSBeep on control commands
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? String {
            markedString = s
        } else if let attr = string as? NSAttributedString {
            markedString = attr.string
        } else {
            markedString = ""
        }
        markedSelectedRange = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        markedString = ""
        markedSelectedRange = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        markedString.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: 0, length: (markedString as NSString).length)
    }

    func hasMarkedText() -> Bool {
        !markedString.isEmpty
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        let snap = session?.emulator.snapshot()
        let col = snap?.cursorCol ?? 0
        let row = snap?.cursorRow ?? 0
        let localRect = NSRect(
            x: paddingX + CGFloat(col) * cellWidth,
            y: paddingY + CGFloat(row) * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
        let inWindow = convert(localRect, to: nil)
        return window.convertToScreen(inWindow)
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }
}
