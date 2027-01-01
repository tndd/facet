import AppKit
import FacetCore
import SwiftUI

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
            if let ctrlByte = TerminalKeyEncoder.controlByte(for: event) {
                session.sendControl(ctrlByte)
                return
            }
        }

        // Special non-character keys (Esc, Enter, Arrows, Tab, Backspace, Delete, Home/End, PgUp/PgDn, F-keys)
        if let seq = TerminalKeyEncoder.specialKeySequence(for: event, applicationCursorKeys: session.emulator.applicationCursorKeys) {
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
