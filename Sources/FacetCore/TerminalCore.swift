import Foundation

// MARK: - Terminal Color & Style

public enum TerminalColor: Equatable, Hashable, Sendable {
    case defaultForeground
    case defaultBackground
    case ansi(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalStyle: Equatable, Hashable, Sendable {
    public var foreground: TerminalColor
    public var background: TerminalColor
    public var bold: Bool
    public var dim: Bool
    public var italic: Bool
    public var underline: Bool
    public var inverse: Bool
    public var hidden: Bool
    public var strikethrough: Bool

    public static let `default` = TerminalStyle(
        foreground: .defaultForeground,
        background: .defaultBackground,
        bold: false,
        dim: false,
        italic: false,
        underline: false,
        inverse: false,
        hidden: false,
        strikethrough: false
    )

    public init(
        foreground: TerminalColor = .defaultForeground,
        background: TerminalColor = .defaultBackground,
        bold: Bool = false,
        dim: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        inverse: Bool = false,
        hidden: Bool = false,
        strikethrough: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
        self.hidden = hidden
        self.strikethrough = strikethrough
    }
}

// MARK: - Terminal Grid Cell

public struct TerminalCell: Equatable, Sendable {
    public var character: Character
    public var style: TerminalStyle
    /// `1` = standard cell, `2` = wide character lead cell, `0` = continuation cell after a wide character.
    public var width: UInt8

    public static let blank = TerminalCell(character: " ", style: .default, width: 1)

    public init(character: Character = " ", style: TerminalStyle = .default, width: UInt8 = 1) {
        self.character = character
        self.style = style
        self.width = width
    }
}

// MARK: - Styled Output Spans (for Warp-style Command Blocks)

public struct TerminalStyledSpan: Equatable, Sendable {
    public var text: String
    public var style: TerminalStyle

    public init(text: String, style: TerminalStyle = .default) {
        self.text = text
        self.style = style
    }
}

/// Lightweight line-oriented output buffer for a single Warp-style command block.
/// Properly handles `\r` progress overwrites, `\b`, `\t`, ANSI colors, and `CSI K` line clears.
public struct TerminalBlockBuffer: Equatable, Sendable {
    public static let maxLines = 1500
    public static let maxColumnsPerLine = 2000

    private var lines: [[TerminalCell]] = [[]]
    private var row: Int = 0
    private var col: Int = 0
    public private(set) var truncatedLineCount: Int = 0

    public init() {}

    public var isEmpty: Bool {
        lines.count == 1 && lines[0].isEmpty
    }

    public var lineCount: Int {
        lines.count
    }

    public mutating func writeScalar(_ scalar: UnicodeScalar, style: TerminalStyle) {
        let ch = Character(scalar)
        let w = TerminalUnicodeWidth.displayWidth(of: scalar)
        guard w > 0 else { return }

        if col >= Self.maxColumnsPerLine {
            return
        }
        ensureColumnCapacity(row: row, col: col)
        lines[row][col] = TerminalCell(character: ch, style: style, width: 1)
        col += 1
    }

    public mutating func carriageReturn() {
        col = 0
    }

    public mutating func lineFeed() {
        row += 1
        col = 0
        if row >= lines.count {
            lines.append([])
        }
        if lines.count > Self.maxLines {
            let excess = lines.count - Self.maxLines
            lines.removeFirst(excess)
            row = max(0, row - excess)
            truncatedLineCount += excess
        }
    }

    public mutating func backspace() {
        if col > 0 {
            col -= 1
        }
    }

    public mutating func tab(style: TerminalStyle) {
        let nextStop = ((col / 8) + 1) * 8
        let target = min(nextStop, Self.maxColumnsPerLine)
        while col < target {
            ensureColumnCapacity(row: row, col: col)
            if lines[row][col].character == " " {
                lines[row][col] = TerminalCell(character: " ", style: style, width: 1)
            }
            col += 1
        }
    }

    public mutating func eraseInLine(mode: Int) {
        guard lines.indices.contains(row) else { return }
        switch mode {
        case 0: // cursor to end
            if col < lines[row].count {
                lines[row].removeSubrange(col..<lines[row].count)
            }
        case 1: // start to cursor
            let end = min(col + 1, lines[row].count)
            for i in 0..<end {
                lines[row][i] = .blank
            }
        case 2: // entire line
            lines[row].removeAll(keepingCapacity: true)
        default:
            break
        }
    }

    public mutating func clear() {
        lines = [[]]
        row = 0
        col = 0
        truncatedLineCount = 0
    }

    /// Converts accumulated cells into compact styled lines, dropping a trailing empty line caused by final `\n`.
    public func renderedLines() -> [[TerminalStyledSpan]] {
        var effectiveCount = lines.count
        while effectiveCount > 0 && lines[effectiveCount - 1].isEmpty {
            effectiveCount -= 1
        }
        guard effectiveCount > 0 else { return [] }

        var output: [[TerminalStyledSpan]] = []
        output.reserveCapacity(effectiveCount)

        for r in 0..<effectiveCount {
            let cells = lines[r]
            if cells.isEmpty {
                output.append([])
                continue
            }
            var spans: [TerminalStyledSpan] = []
            var currentText = ""
            var currentStyle = cells[0].style
            for cell in cells {
                if cell.style == currentStyle {
                    currentText.append(cell.character)
                } else {
                    if !currentText.isEmpty {
                        spans.append(TerminalStyledSpan(text: currentText, style: currentStyle))
                    }
                    currentText = String(cell.character)
                    currentStyle = cell.style
                }
            }
            if !currentText.isEmpty {
                spans.append(TerminalStyledSpan(text: currentText, style: currentStyle))
            }
            output.append(spans)
        }
        return output
    }

    public static func plainText(from renderedLines: [[TerminalStyledSpan]]) -> String {
        renderedLines.map { line in
            line.map(\.text).joined()
        }.joined(separator: "\n")
    }

    public func plainText() -> String {
        Self.plainText(from: renderedLines())
    }

    private mutating func ensureColumnCapacity(row: Int, col: Int) {
        while lines.count <= row {
            lines.append([])
        }
        if lines[row].count <= col {
            lines[row].append(contentsOf: repeatElement(TerminalCell.blank, count: col - lines[row].count + 1))
        }
    }
}

// MARK: - Terminal Events & Snapshot

public enum TerminalEmulatorEvent: Equatable, Sendable {
    case shellReady
    case commandStarted
    case commandFinished(exitCode: Int)
    case cwdChanged(String)
    case titleChanged(String)
    case alternateScreenChanged(Bool)
    case deviceResponse(String)
}

public struct TerminalScreenSnapshot: Equatable, Sendable {
    public let cols: Int
    public let rows: Int
    public let grid: [[TerminalCell]]
    public let cursorRow: Int
    public let cursorCol: Int
    public let cursorVisible: Bool
    public let isAlternateScreen: Bool
    public let applicationCursorKeys: Bool
    public let bracketedPasteMode: Bool
}

// MARK: - Unicode Display Width (ASCII fast-path + East Asian Wide / Emoji)

public enum TerminalUnicodeWidth {
    public static func displayWidth(of scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        if v < 0x20 || v == 0x7F { return 0 }
        if v < 0x7F { return 1 }

        // Combining diacritical marks & zero-width joiners/variation selectors
        if (0x0300...0x036F).contains(v)
            || (0x1AB0...0x1AFF).contains(v)
            || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v)
            || (0xFE00...0xFE0F).contains(v)
            || (0xFE20...0xFE2F).contains(v)
            || v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF {
            return 0
        }

        // East Asian Wide & Fullwidth ranges (CJK, Kana, Hangul, Fullwidth punctuation, Emoji)
        if (0x1100...0x115F).contains(v)
            || (0x2329...0x232A).contains(v)
            || (0x2E80...0x303E).contains(v)
            || (0x3040...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0xA4CF).contains(v)
            || (0xA960...0xA97F).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v) {
            return 2
        }

        return 1
    }
}

// MARK: - VT100 / xterm Terminal Emulator + OSC 633 Shell Integration

public final class TerminalEmulator {
    private enum ParserState {
        case ground
        case escape
        case escapeIntermediate(UInt8)
        case csi
        case osc
        case oscEsc
        case dcsOrSkip
        case dcsEsc
    }

    private struct SavedCursorState {
        var row: Int
        var col: Int
        var style: TerminalStyle
        var pendingWrap: Bool
    }

    public private(set) var cols: Int
    public private(set) var rows: Int

    private var primaryGrid: [[TerminalCell]]
    private var alternateGrid: [[TerminalCell]]
    private var isAltScreen: Bool = false

    private var cursorRow: Int = 0
    private var cursorCol: Int = 0
    private var pendingWrap: Bool = false
    private var scrollTop: Int = 0
    private var scrollBottom: Int

    private var currentStyle: TerminalStyle = .default
    private var savedPrimaryCursor: SavedCursorState?
    private var savedAlternateCursor: SavedCursorState?

    public private(set) var cursorVisible: Bool = true
    public private(set) var autoWrap: Bool = true
    public private(set) var applicationCursorKeys: Bool = false
    public private(set) var bracketedPasteMode: Bool = false
    public var isDarkAppearance: Bool = true

    /// Optional active block output buffer fed automatically while NOT in alternate screen.
    public var activeBlockBuffer: TerminalBlockBuffer?

    /// Events generated by the most recent `feed(_:)` call or delivered through `onEvent`.
    public var onEvent: ((TerminalEmulatorEvent) -> Void)?

    private var parserState: ParserState = .ground
    private var csiBuffer: [UInt8] = []
    private var oscBuffer: [UInt8] = []
    private var utf8Pending: [UInt8] = []

    public init(cols: Int = 80, rows: Int = 24) {
        let clampedCols = max(10, cols)
        let clampedRows = max(4, rows)
        self.cols = clampedCols
        self.rows = clampedRows
        self.scrollBottom = clampedRows - 1
        self.primaryGrid = Self.makeGrid(cols: clampedCols, rows: clampedRows)
        self.alternateGrid = Self.makeGrid(cols: clampedCols, rows: clampedRows)
    }

    public var isAlternateScreen: Bool { isAltScreen }

    public func snapshot() -> TerminalScreenSnapshot {
        TerminalScreenSnapshot(
            cols: cols,
            rows: rows,
            grid: isAltScreen ? alternateGrid : primaryGrid,
            cursorRow: cursorRow,
            cursorCol: cursorCol,
            cursorVisible: cursorVisible,
            isAlternateScreen: isAltScreen,
            applicationCursorKeys: applicationCursorKeys,
            bracketedPasteMode: bracketedPasteMode
        )
    }

    public func resize(cols newCols: Int, rows newRows: Int) {
        let c = max(10, newCols)
        let r = max(4, newRows)
        guard c != cols || r != rows else { return }

        primaryGrid = Self.resizeGrid(primaryGrid, toCols: c, rows: r)
        alternateGrid = Self.resizeGrid(alternateGrid, toCols: c, rows: r)
        cols = c
        rows = r
        scrollTop = 0
        scrollBottom = r - 1
        cursorRow = min(cursorRow, r - 1)
        cursorCol = min(cursorCol, c - 1)
        pendingWrap = false
    }

    public func reset() {
        primaryGrid = Self.makeGrid(cols: cols, rows: rows)
        alternateGrid = Self.makeGrid(cols: cols, rows: rows)
        let wasAlt = isAltScreen
        isAltScreen = false
        cursorRow = 0
        cursorCol = 0
        pendingWrap = false
        scrollTop = 0
        scrollBottom = rows - 1
        currentStyle = .default
        savedPrimaryCursor = nil
        savedAlternateCursor = nil
        cursorVisible = true
        autoWrap = true
        applicationCursorKeys = false
        bracketedPasteMode = false
        parserState = .ground
        csiBuffer.removeAll(keepingCapacity: true)
        oscBuffer.removeAll(keepingCapacity: true)
        utf8Pending.removeAll(keepingCapacity: true)
        if wasAlt {
            emit(.alternateScreenChanged(false))
        }
    }

    /// Feeds raw PTY bytes into the terminal state machine.
    public func feed(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            feedBytes(UnsafeBufferPointer(start: ptr, count: data.count))
        }
    }

    public func feed(_ string: String) {
        feed(Data(string.utf8))
    }

    private func feedBytes(_ bytes: UnsafeBufferPointer<UInt8>) {
        for byte in bytes {
            switch parserState {
            case .ground:
                handleGroundByte(byte)
            case .escape:
                handleEscapeByte(byte)
            case .escapeIntermediate:
                // Consume final character of 3-byte ESC sequence (e.g. ESC ( B)
                if byte >= 0x30 && byte <= 0x7E {
                    parserState = .ground
                } else if byte == 0x1B {
                    parserState = .escape
                }
            case .csi:
                handleCSIByte(byte)
            case .osc:
                handleOSCByte(byte)
            case .oscEsc:
                if byte == 0x5C { // '\' -> ST (ESC \)
                    dispatchOSC()
                    parserState = .ground
                } else {
                    dispatchOSC()
                    parserState = .escape
                    handleEscapeByte(byte)
                }
            case .dcsOrSkip:
                if byte == 0x1B {
                    parserState = .dcsEsc
                } else if byte == 0x07 {
                    parserState = .ground
                }
            case .dcsEsc:
                if byte == 0x5C {
                    parserState = .ground
                } else if byte != 0x1B {
                    parserState = .dcsOrSkip
                }
            }
        }
    }

    // MARK: - Ground & UTF-8 Decoding

    private func handleGroundByte(_ byte: UInt8) {
        if !utf8Pending.isEmpty {
            if (byte & 0xC0) == 0x80 {
                utf8Pending.append(byte)
                if let expected = expectedUTF8Length(utf8Pending[0]), utf8Pending.count == expected {
                    if let decoded = String(bytes: utf8Pending, encoding: .utf8) {
                        for scalar in decoded.unicodeScalars {
                            putScalar(scalar)
                        }
                    }
                    utf8Pending.removeAll(keepingCapacity: true)
                }
                return
            } else {
                // Invalid/interrupted UTF-8 sequence; drop pending bytes and process current byte cleanly
                utf8Pending.removeAll(keepingCapacity: true)
            }
        }

        if byte >= 0x20 && byte < 0x7F {
            putScalar(UnicodeScalar(byte))
            return
        }

        if byte >= 0xC2 && byte <= 0xF4 {
            utf8Pending.append(byte)
            return
        }

        switch byte {
        case 0x1B: // ESC
            parserState = .escape
        case 0x0D: // CR
            cursorCol = 0
            pendingWrap = false
            if !isAltScreen { activeBlockBuffer?.carriageReturn() }
        case 0x0A, 0x0B, 0x0C: // LF, VT, FF
            lineFeed()
            if !isAltScreen { activeBlockBuffer?.lineFeed() }
        case 0x08: // BS
            pendingWrap = false
            if cursorCol > 0 { cursorCol -= 1 }
            if !isAltScreen { activeBlockBuffer?.backspace() }
        case 0x09: // TAB
            let nextTab = min(cols - 1, ((cursorCol / 8) + 1) * 8)
            cursorCol = nextTab
            pendingWrap = false
            if !isAltScreen { activeBlockBuffer?.tab(style: currentStyle) }
        case 0x07, 0x00, 0x0E, 0x0F, 0x7F:
            break
        default:
            break
        }
    }

    private func expectedUTF8Length(_ lead: UInt8) -> Int? {
        if (lead & 0xE0) == 0xC0 { return 2 }
        if (lead & 0xF0) == 0xE0 { return 3 }
        if (lead & 0xF8) == 0xF0 { return 4 }
        return nil
    }

    // MARK: - ESC Sequences

    private func handleEscapeByte(_ byte: UInt8) {
        switch byte {
        case 0x5B: // '[' -> CSI
            csiBuffer.removeAll(keepingCapacity: true)
            parserState = .csi
        case 0x5D: // ']' -> OSC
            oscBuffer.removeAll(keepingCapacity: true)
            parserState = .osc
        case 0x50, 0x5E, 0x5F: // DCS (P), PM (^), APC (_) -> skip until ST
            parserState = .dcsOrSkip
        case 0x28, 0x29, 0x2A, 0x2B, 0x23: // Character set / DECALN intermediate
            parserState = .escapeIntermediate(byte)
        case 0x37: // '7' DECSC save cursor
            saveCursor()
            parserState = .ground
        case 0x38: // '8' DECRC restore cursor
            restoreCursor()
            parserState = .ground
        case 0x44: // 'D' IND
            lineFeed()
            parserState = .ground
        case 0x45: // 'E' NEL
            cursorCol = 0
            lineFeed()
            parserState = .ground
        case 0x4D: // 'M' RI (Reverse Index — essential for vim/less upward scroll!)
            reverseIndex()
            parserState = .ground
        case 0x63: // 'c' RIS full reset
            reset()
        case 0x3D, 0x3E: // '=' application keypad, '>' normal keypad
            parserState = .ground
        default:
            parserState = .ground
        }
    }

    // MARK: - CSI Sequences

    private func handleCSIByte(_ byte: UInt8) {
        // C0 controls can appear inside CSI in rare cases
        if byte == 0x1B {
            parserState = .escape
            return
        }
        if byte >= 0x40 && byte <= 0x7E {
            dispatchCSI(finalByte: byte)
            parserState = .ground
        } else {
            if csiBuffer.count < 128 {
                csiBuffer.append(byte)
            }
        }
    }

    private func dispatchCSI(finalByte: UInt8) {
        let rawParams = String(bytes: csiBuffer, encoding: .ascii) ?? ""
        let isPrivate = rawParams.hasPrefix("?")
        let isGreater = rawParams.hasPrefix(">")
        let paramBody: Substring
        if isPrivate || isGreater {
            paramBody = rawParams.dropFirst()
        } else {
            paramBody = rawParams[...]
        }

        // Handle SGR separately because it supports colon sub-params and multiple attributes
        if finalByte == 0x6D && !isPrivate && !isGreater { // 'm'
            applySGR(paramBody)
            return
        }

        let params = parseNumericParams(paramBody)
        func param(_ index: Int, default defaultVal: Int) -> Int {
            guard index < params.count, let v = params[index], v > 0 else { return defaultVal }
            return v
        }
        func paramAllowZero(_ index: Int, default defaultVal: Int) -> Int {
            guard index < params.count, let v = params[index] else { return defaultVal }
            return v
        }

        if isPrivate {
            switch finalByte {
            case 0x68: // 'h' DECSET
                for p in params.compactMap({ $0 }) { setPrivateMode(p, enabled: true) }
            case 0x6C: // 'l' DECRST
                for p in params.compactMap({ $0 }) { setPrivateMode(p, enabled: false) }
            default:
                break
            }
            return
        }

        if isGreater {
            if finalByte == 0x63 { // Secondary DA `CSI > c`
                emit(.deviceResponse("\u{1B}[>0;276;0c"))
            }
            return
        }

        switch finalByte {
        case 0x41: // 'A' CUU cursor up
            pendingWrap = false
            cursorRow = max(0, cursorRow - param(0, default: 1))
        case 0x42: // 'B' CUD cursor down
            pendingWrap = false
            cursorRow = min(rows - 1, cursorRow + param(0, default: 1))
        case 0x43: // 'C' CUF cursor forward
            pendingWrap = false
            cursorCol = min(cols - 1, cursorCol + param(0, default: 1))
        case 0x44: // 'D' CUB cursor backward
            pendingWrap = false
            cursorCol = max(0, cursorCol - param(0, default: 1))
        case 0x45: // 'E' CNL cursor next line
            pendingWrap = false
            cursorRow = min(rows - 1, cursorRow + param(0, default: 1))
            cursorCol = 0
        case 0x46: // 'F' CPL cursor previous line
            pendingWrap = false
            cursorRow = max(0, cursorRow - param(0, default: 1))
            cursorCol = 0
        case 0x47, 0x60: // 'G', '`' CHA cursor horizontal absolute (1-based)
            pendingWrap = false
            cursorCol = max(0, min(cols - 1, param(0, default: 1) - 1))
        case 0x64: // 'd' VPA vertical position absolute (1-based)
            pendingWrap = false
            cursorRow = max(0, min(rows - 1, param(0, default: 1) - 1))
        case 0x48, 0x66: // 'H', 'f' CUP cursor position (1-based row;col)
            pendingWrap = false
            cursorRow = max(0, min(rows - 1, param(0, default: 1) - 1))
            cursorCol = max(0, min(cols - 1, param(1, default: 1) - 1))
        case 0x4A: // 'J' ED erase display
            eraseDisplay(mode: paramAllowZero(0, default: 0))
        case 0x4B: // 'K' EL erase line
            let mode = paramAllowZero(0, default: 0)
            eraseLine(mode: mode)
            if !isAltScreen { activeBlockBuffer?.eraseInLine(mode: mode) }
        case 0x58: // 'X' ECH erase characters
            eraseCharacters(count: param(0, default: 1))
        case 0x4C: // 'L' IL insert lines
            insertLines(count: param(0, default: 1))
        case 0x4D: // 'M' DL delete lines
            deleteLines(count: param(0, default: 1))
        case 0x40: // '@' ICH insert blank characters
            insertCharacters(count: param(0, default: 1))
        case 0x50: // 'P' DCH delete characters
            deleteCharacters(count: param(0, default: 1))
        case 0x53: // 'S' SU scroll up
            scrollUp(count: param(0, default: 1))
        case 0x54: // 'T' SD scroll down
            scrollDown(count: param(0, default: 1))
        case 0x72: // 'r' DECSTBM set scrolling region
            let top = max(1, min(rows, param(0, default: 1))) - 1
            let bottom = max(1, min(rows, param(1, default: rows))) - 1
            if top < bottom {
                scrollTop = top
                scrollBottom = bottom
            } else {
                scrollTop = 0
                scrollBottom = rows - 1
            }
            cursorRow = 0
            cursorCol = 0
            pendingWrap = false
        case 0x73: // 's' SCP save cursor
            saveCursor()
        case 0x75: // 'u' RCP restore cursor
            restoreCursor()
        case 0x6E: // 'n' DSR device status report
            let mode = paramAllowZero(0, default: 0)
            if mode == 6 {
                emit(.deviceResponse("\u{1B}[\(cursorRow + 1);\(cursorCol + 1)R"))
            } else if mode == 5 {
                emit(.deviceResponse("\u{1B}[0n"))
            }
        case 0x63: // 'c' Primary DA
            emit(.deviceResponse("\u{1B}[?1;2c"))
        default:
            break
        }
    }

    private func parseNumericParams(_ body: Substring) -> [Int?] {
        guard !body.isEmpty else { return [] }
        // Strip trailing intermediate bytes like space or `!` (e.g. `CSI 2 SP q` cursor style)
        let cleaned = body.prefix { $0.isNumber || $0 == ";" }
        guard !cleaned.isEmpty else { return [] }
        return cleaned.split(separator: ";", omittingEmptySubsequences: false).map { part in
            part.isEmpty ? nil : Int(part)
        }
    }

    private func setPrivateMode(_ mode: Int, enabled: Bool) {
        switch mode {
        case 1: // DECCKM application cursor keys
            applicationCursorKeys = enabled
        case 7: // DECAWM auto-wrap
            autoWrap = enabled
        case 25: // DECTCEM cursor visible
            cursorVisible = enabled
        case 47, 1047, 1049: // Alternate Screen Buffer
            if enabled {
                if mode == 1049 { saveCursor() }
                if !isAltScreen {
                    isAltScreen = true
                    alternateGrid = Self.makeGrid(cols: cols, rows: rows)
                    cursorRow = 0
                    cursorCol = 0
                    pendingWrap = false
                    scrollTop = 0
                    scrollBottom = rows - 1
                    emit(.alternateScreenChanged(true))
                }
            } else {
                if isAltScreen {
                    isAltScreen = false
                    scrollTop = 0
                    scrollBottom = rows - 1
                    if mode == 1049 { restoreCursor() }
                    pendingWrap = false
                    emit(.alternateScreenChanged(false))
                }
            }
        case 2004: // Bracketed paste
            bracketedPasteMode = enabled
        default:
            break
        }
    }

    // MARK: - SGR (Colors & Text Attributes)

    private func applySGR(_ body: Substring) {
        if body.isEmpty {
            currentStyle = .default
            return
        }
        // Normalize colon sub-parameters (e.g. `38:2::r:g:b` or `38:5:n`) into integer list
        let normalized = body.replacingOccurrences(of: ":", with: ";")
        let codes = normalized.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }

        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0:
                currentStyle = .default
            case 1:
                currentStyle.bold = true
            case 2:
                currentStyle.dim = true
            case 3:
                currentStyle.italic = true
            case 4:
                currentStyle.underline = true
            case 7:
                currentStyle.inverse = true
            case 8:
                currentStyle.hidden = true
            case 9:
                currentStyle.strikethrough = true
            case 22:
                currentStyle.bold = false
                currentStyle.dim = false
            case 23:
                currentStyle.italic = false
            case 24:
                currentStyle.underline = false
            case 27:
                currentStyle.inverse = false
            case 28:
                currentStyle.hidden = false
            case 29:
                currentStyle.strikethrough = false
            case 30...37:
                currentStyle.foreground = .ansi(UInt8(code - 30))
            case 38:
                if let (color, consumed) = parseExtendedColor(codes, startIndex: i) {
                    currentStyle.foreground = color
                    i += consumed
                }
            case 39:
                currentStyle.foreground = .defaultForeground
            case 40...47:
                currentStyle.background = .ansi(UInt8(code - 40))
            case 48:
                if let (color, consumed) = parseExtendedColor(codes, startIndex: i) {
                    currentStyle.background = color
                    i += consumed
                }
            case 49:
                currentStyle.background = .defaultBackground
            case 90...97:
                currentStyle.foreground = .ansi(UInt8(code - 90 + 8))
            case 100...107:
                currentStyle.background = .ansi(UInt8(code - 100 + 8))
            default:
                break
            }
            i += 1
        }
    }

    private func parseExtendedColor(_ codes: [Int], startIndex i: Int) -> (TerminalColor, Int)? {
        guard i + 1 < codes.count else { return nil }
        let mode = codes[i + 1]
        if mode == 5, i + 2 < codes.count {
            let idx = UInt8(max(0, min(255, codes[i + 2])))
            return (.ansi(idx), 2)
        }
        if mode == 2 {
            // Supports both `38;2;r;g;b` and ISO colon-form `38;2;;r;g;b` (colorspace slot = 0)
            if i + 4 < codes.count {
                let r = UInt8(max(0, min(255, codes[i + 2])))
                let g = UInt8(max(0, min(255, codes[i + 3])))
                let b = UInt8(max(0, min(255, codes[i + 4])))
                return (.rgb(r, g, b), 4)
            }
        }
        return nil
    }

    // MARK: - OSC Sequences (Shell Integration 633, Window Title, Color Queries)

    private func handleOSCByte(_ byte: UInt8) {
        if byte == 0x07 { // BEL terminates OSC
            dispatchOSC()
            parserState = .ground
        } else if byte == 0x1B {
            parserState = .oscEsc
        } else {
            if oscBuffer.count < 4096 {
                oscBuffer.append(byte)
            }
        }
    }

    private func dispatchOSC() {
        guard let payload = String(bytes: oscBuffer, encoding: .utf8) else { return }
        oscBuffer.removeAll(keepingCapacity: true)

        guard let semiIdx = payload.firstIndex(of: ";") else { return }
        let code = payload[..<semiIdx]
        let rest = String(payload[payload.index(after: semiIdx)...])

        switch code {
        case "0", "2":
            emit(.titleChanged(rest))
        case "10": // Foreground color query (vim queries this on startup!)
            if rest == "?" {
                let rgb = isDarkAppearance ? "rgb:e8e8/ecec/f2f2" : "rgb:1e1e/2222/2828"
                emit(.deviceResponse("\u{1B}]10;\(rgb)\u{1B}\\"))
            }
        case "11": // Background color query (vim uses this to detect dark/light background!)
            if rest == "?" {
                let rgb = isDarkAppearance ? "rgb:1414/1616/1a1a" : "rgb:f6f6/f7f7/f9f9"
                emit(.deviceResponse("\u{1B}]11;\(rgb)\u{1B}\\"))
            }
        case "633": // VS Code / Facet Shell Integration markers
            handleShellIntegrationOSC(rest)
        default:
            break
        }
    }

    private func handleShellIntegrationOSC(_ body: String) {
        if body == "A" {
            emit(.shellReady)
        } else if body == "C" {
            emit(.commandStarted)
        } else if body == "D" {
            emit(.commandFinished(exitCode: 0))
        } else if body.hasPrefix("D;") {
            let codeStr = body.dropFirst(2).split(separator: ";").first ?? "0"
            emit(.commandFinished(exitCode: Int(codeStr) ?? 0))
        } else if body.hasPrefix("P;Cwd=") {
            let path = String(body.dropFirst("P;Cwd=".count))
            if !path.isEmpty {
                emit(.cwdChanged(path))
            }
        }
    }

    // MARK: - Grid Operations

    private var activeGrid: [[TerminalCell]] {
        get { isAltScreen ? alternateGrid : primaryGrid }
        set {
            if isAltScreen {
                alternateGrid = newValue
            } else {
                primaryGrid = newValue
            }
        }
    }

    private func putScalar(_ scalar: UnicodeScalar) {
        if !isAltScreen {
            activeBlockBuffer?.writeScalar(scalar, style: currentStyle)
        }

        let width = TerminalUnicodeWidth.displayWidth(of: scalar)
        guard width > 0 else { return }

        if pendingWrap {
            if autoWrap {
                cursorCol = 0
                lineFeed()
            }
            pendingWrap = false
        }

        // If a wide character does not fit in the final column, wrap early
        if width == 2 && cursorCol == cols - 1 {
            if autoWrap {
                setCell(row: cursorRow, col: cursorCol, cell: .blank)
                cursorCol = 0
                lineFeed()
            } else {
                return
            }
        }

        // Clean up any wide character partially overwritten at target column
        clearWideOverlap(row: cursorRow, col: cursorCol)
        if width == 2 && cursorCol + 1 < cols {
            clearWideOverlap(row: cursorRow, col: cursorCol + 1)
        }

        let ch = Character(scalar)
        setCell(row: cursorRow, col: cursorCol, cell: TerminalCell(character: ch, style: currentStyle, width: UInt8(width)))
        if width == 2 && cursorCol + 1 < cols {
            setCell(row: cursorRow, col: cursorCol + 1, cell: TerminalCell(character: " ", style: currentStyle, width: 0))
        }

        let nextCol = cursorCol + width
        if nextCol >= cols {
            cursorCol = cols - 1
            pendingWrap = true
        } else {
            cursorCol = nextCol
        }
    }

    private func clearWideOverlap(row: Int, col: Int) {
        guard row >= 0 && row < rows && col >= 0 && col < cols else { return }
        let existing = activeGrid[row][col]
        if existing.width == 0 && col > 0 {
            setCell(row: row, col: col - 1, cell: .blank)
        } else if existing.width == 2 && col + 1 < cols {
            setCell(row: row, col: col + 1, cell: .blank)
        }
    }

    private func setCell(row: Int, col: Int, cell: TerminalCell) {
        guard row >= 0 && row < rows && col >= 0 && col < cols else { return }
        if isAltScreen {
            alternateGrid[row][col] = cell
        } else {
            primaryGrid[row][col] = cell
        }
    }

    private func lineFeed() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(count: 1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        pendingWrap = false
        if cursorRow == scrollTop {
            scrollDown(count: 1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUp(count: Int) {
        let top = max(0, min(scrollTop, rows - 1))
        let bottom = max(top, min(scrollBottom, rows - 1))
        let regionHeight = bottom - top + 1
        let n = min(count, regionHeight)
        guard n > 0 else { return }

        var g = activeGrid
        let blankRow = Self.makeBlankRow(cols: cols, style: eraseStyle())
        if bottom - top + 1 > n {
            for r in top...(bottom - n) {
                g[r] = g[r + n]
            }
        }
        for r in (bottom - n + 1)...bottom {
            g[r] = blankRow
        }
        activeGrid = g
    }

    private func scrollDown(count: Int) {
        let top = max(0, min(scrollTop, rows - 1))
        let bottom = max(top, min(scrollBottom, rows - 1))
        let regionHeight = bottom - top + 1
        let n = min(count, regionHeight)
        guard n > 0 else { return }

        var g = activeGrid
        let blankRow = Self.makeBlankRow(cols: cols, style: eraseStyle())
        if bottom - top + 1 > n {
            for r in stride(from: bottom, through: top + n, by: -1) {
                g[r] = g[r - n]
            }
        }
        for r in top..<(top + n) {
            g[r] = blankRow
        }
        activeGrid = g
    }

    private func insertLines(count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let savedTop = scrollTop
        scrollTop = cursorRow
        scrollDown(count: count)
        scrollTop = savedTop
    }

    private func deleteLines(count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let savedTop = scrollTop
        scrollTop = cursorRow
        scrollUp(count: count)
        scrollTop = savedTop
    }

    private func insertCharacters(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        var g = activeGrid
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        for c in stride(from: cols - 1, through: cursorCol + n, by: -1) {
            g[cursorRow][c] = g[cursorRow][c - n]
        }
        for c in cursorCol..<(cursorCol + n) {
            g[cursorRow][c] = blank
        }
        activeGrid = g
    }

    private func deleteCharacters(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        var g = activeGrid
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        for c in cursorCol..<(cols - n) {
            g[cursorRow][c] = g[cursorRow][c + n]
        }
        for c in (cols - n)..<cols {
            g[cursorRow][c] = blank
        }
        activeGrid = g
    }

    private func eraseCharacters(count: Int) {
        let end = min(cols, cursorCol + count)
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        var g = activeGrid
        for c in cursorCol..<end {
            g[cursorRow][c] = blank
        }
        activeGrid = g
    }

    private func eraseLine(mode: Int) {
        var g = activeGrid
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        switch mode {
        case 0:
            for c in cursorCol..<cols { g[cursorRow][c] = blank }
        case 1:
            for c in 0...min(cursorCol, cols - 1) { g[cursorRow][c] = blank }
        case 2:
            g[cursorRow] = Self.makeBlankRow(cols: cols, style: eraseStyle())
        default:
            break
        }
        activeGrid = g
    }

    private func eraseDisplay(mode: Int) {
        var g = activeGrid
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        let blankRow = Self.makeBlankRow(cols: cols, style: eraseStyle())
        switch mode {
        case 0:
            for c in cursorCol..<cols { g[cursorRow][c] = blank }
            if cursorRow + 1 < rows {
                for r in (cursorRow + 1)..<rows { g[r] = blankRow }
            }
        case 1:
            if cursorRow > 0 {
                for r in 0..<cursorRow { g[r] = blankRow }
            }
            for c in 0...min(cursorCol, cols - 1) { g[cursorRow][c] = blank }
        case 2, 3:
            g = Self.makeGrid(cols: cols, rows: rows, style: eraseStyle())
        default:
            break
        }
        activeGrid = g
    }

    private func eraseStyle() -> TerminalStyle {
        var s = TerminalStyle.default
        s.background = currentStyle.background
        return s
    }

    private func saveCursor() {
        let state = SavedCursorState(row: cursorRow, col: cursorCol, style: currentStyle, pendingWrap: pendingWrap)
        if isAltScreen {
            savedAlternateCursor = state
        } else {
            savedPrimaryCursor = state
        }
    }

    private func restoreCursor() {
        let state = isAltScreen ? savedAlternateCursor : savedPrimaryCursor
        guard let state else { return }
        cursorRow = max(0, min(rows - 1, state.row))
        cursorCol = max(0, min(cols - 1, state.col))
        currentStyle = state.style
        pendingWrap = state.pendingWrap
    }

    private func emit(_ event: TerminalEmulatorEvent) {
        onEvent?(event)
    }

    private static func makeBlankRow(cols: Int, style: TerminalStyle = .default) -> [TerminalCell] {
        Array(repeating: TerminalCell(character: " ", style: style, width: 1), count: cols)
    }

    private static func makeGrid(cols: Int, rows: Int, style: TerminalStyle = .default) -> [[TerminalCell]] {
        Array(repeating: makeBlankRow(cols: cols, style: style), count: rows)
    }

    private static func resizeGrid(_ grid: [[TerminalCell]], toCols newCols: Int, rows newRows: Int) -> [[TerminalCell]] {
        var next = makeGrid(cols: newCols, rows: newRows)
        let copyRows = min(grid.count, newRows)
        for r in 0..<copyRows {
            let copyCols = min(grid[r].count, newCols)
            for c in 0..<copyCols {
                next[r][c] = grid[r][c]
            }
            // Avoid leaving a dangling half of a wide char at the right boundary
            if copyCols > 0 && next[r][copyCols - 1].width == 2 {
                next[r][copyCols - 1] = .blank
            }
        }
        return next
    }
}
