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
/// Properly handles `\r` progress overwrites, `\b`, `\t`, wide CJK/emoji cells, combining scalars, ANSI colors, and `CSI K` line clears.
public struct TerminalBlockBuffer: Equatable, Sendable {
    public static let maxLines = 1500
    public static let maxColumnsPerLine = 2000
    private static let compactionThreshold = 512

    private var lines: [[TerminalCell]] = [[]]
    private var headIndex: Int = 0
    private var row: Int = 0
    private var col: Int = 0
    public private(set) var truncatedLineCount: Int = 0

    public init() {}

    public static func == (lhs: TerminalBlockBuffer, rhs: TerminalBlockBuffer) -> Bool {
        lhs.row == rhs.row
            && lhs.col == rhs.col
            && lhs.truncatedLineCount == rhs.truncatedLineCount
            && lhs.lines[lhs.headIndex...].elementsEqual(rhs.lines[rhs.headIndex...])
    }

    public var isEmpty: Bool {
        lineCount == 1 && lines[headIndex].isEmpty
    }

    public var lineCount: Int {
        lines.count - headIndex
    }

    public mutating func writeScalar(_ scalar: UnicodeScalar, style: TerminalStyle) {
        if TerminalUnicodeWidth.isCombiningOrZeroWidth(scalar) {
            appendCombiningScalar(scalar)
            return
        }

        let w = TerminalUnicodeWidth.displayWidth(of: scalar)
        guard w > 0 else { return }

        // Handle ZWJ emoji sequences (previous lead character ended with U+200D)
        if appendIfZWJContinuation(scalar) {
            return
        }

        if col >= Self.maxColumnsPerLine {
            return
        }
        let targetCol = col
        let neededEnd = (w == 2 && targetCol + 1 < Self.maxColumnsPerLine) ? targetCol + 1 : targetCol
        ensureColumnCapacity(row: row, col: neededEnd)

        let storageRow = headIndex + row
        clearWideOverlap(storageRow: storageRow, col: targetCol)
        if w == 2 && targetCol + 1 < Self.maxColumnsPerLine {
            clearWideOverlap(storageRow: storageRow, col: targetCol + 1)
        }

        let ch = Character(scalar)
        if w == 2 && targetCol + 1 < Self.maxColumnsPerLine {
            lines[storageRow][targetCol] = TerminalCell(character: ch, style: style, width: 2)
            lines[storageRow][targetCol + 1] = TerminalCell(character: " ", style: style, width: 0)
            col += 2
        } else {
            lines[storageRow][targetCol] = TerminalCell(character: ch, style: style, width: 1)
            col += 1
        }
    }

    public mutating func carriageReturn() {
        col = 0
    }

    public mutating func lineFeed() {
        row += 1
        col = 0
        if row >= lineCount {
            lines.append([])
        }
        let currentCount = lineCount
        if currentCount > Self.maxLines {
            let excess = currentCount - Self.maxLines
            headIndex += excess
            row = max(0, row - excess)
            truncatedLineCount += excess
            if headIndex >= Self.compactionThreshold {
                lines.removeFirst(headIndex)
                headIndex = 0
            }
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
        let storageRow = headIndex + row
        while col < target {
            ensureColumnCapacity(row: row, col: col)
            if lines[storageRow][col].character == " " && lines[storageRow][col].width == 1 {
                lines[storageRow][col] = TerminalCell(character: " ", style: style, width: 1)
            }
            col += 1
        }
    }

    public mutating func eraseInLine(mode: Int) {
        let storageRow = headIndex + row
        guard lines.indices.contains(storageRow) else { return }
        switch mode {
        case 0: // cursor to end
            if col < lines[storageRow].count {
                clearWideOverlap(storageRow: storageRow, col: col)
                lines[storageRow].removeSubrange(col..<lines[storageRow].count)
            }
        case 1: // start to cursor
            let end = min(col + 1, lines[storageRow].count)
            if end > 0 && end < lines[storageRow].count && lines[storageRow][end].width == 0 {
                lines[storageRow][end] = .blank
            }
            for i in 0..<end {
                lines[storageRow][i] = .blank
            }
        case 2: // entire line
            lines[storageRow].removeAll(keepingCapacity: true)
        default:
            break
        }
    }

    public mutating func clear() {
        lines = [[]]
        headIndex = 0
        row = 0
        col = 0
        truncatedLineCount = 0
    }

    /// Converts accumulated cells into compact styled lines, dropping a trailing empty line caused by final `\n`.
    public func renderedLines() -> [[TerminalStyledSpan]] {
        var effectiveCount = lineCount
        while effectiveCount > 0 && lines[headIndex + effectiveCount - 1].isEmpty {
            effectiveCount -= 1
        }
        guard effectiveCount > 0 else { return [] }

        var output: [[TerminalStyledSpan]] = []
        output.reserveCapacity(effectiveCount)

        for r in 0..<effectiveCount {
            let cells = lines[headIndex + r]
            if cells.isEmpty {
                output.append([])
                continue
            }
            var spans: [TerminalStyledSpan] = []
            var currentText = ""
            var currentStyle: TerminalStyle?
            for cell in cells {
                if cell.width == 0 { continue }
                if let style = currentStyle {
                    if cell.style == style {
                        currentText.append(cell.character)
                    } else {
                        if !currentText.isEmpty {
                            spans.append(TerminalStyledSpan(text: currentText, style: style))
                        }
                        currentText = String(cell.character)
                        currentStyle = cell.style
                    }
                } else {
                    currentText = String(cell.character)
                    currentStyle = cell.style
                }
            }
            if !currentText.isEmpty, let style = currentStyle {
                spans.append(TerminalStyledSpan(text: currentText, style: style))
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
        while lineCount <= row {
            lines.append([])
        }
        let storageRow = headIndex + row
        if lines[storageRow].count <= col {
            lines[storageRow].append(contentsOf: repeatElement(TerminalCell.blank, count: col - lines[storageRow].count + 1))
        }
    }

    private mutating func clearWideOverlap(storageRow: Int, col: Int) {
        guard lines.indices.contains(storageRow), col >= 0, col < lines[storageRow].count else { return }
        let existing = lines[storageRow][col]
        if existing.width == 0 && col > 0 {
            lines[storageRow][col - 1] = .blank
        } else if existing.width == 2 && col + 1 < lines[storageRow].count {
            lines[storageRow][col + 1] = .blank
        }
    }

    private mutating func appendCombiningScalar(_ scalar: UnicodeScalar) {
        let storageRow = headIndex + row
        guard lines.indices.contains(storageRow), col > 0 else { return }
        var leadCol = min(col - 1, lines[storageRow].count - 1)
        if leadCol > 0 && lines[storageRow][leadCol].width == 0 {
            leadCol -= 1
        }
        guard leadCol >= 0, leadCol < lines[storageRow].count else { return }
        lines[storageRow][leadCol].character = TerminalUnicodeWidth.combine(scalar, onto: lines[storageRow][leadCol].character)
    }

    private mutating func appendIfZWJContinuation(_ scalar: UnicodeScalar) -> Bool {
        let storageRow = headIndex + row
        guard lines.indices.contains(storageRow), col > 0 else { return false }
        var leadCol = min(col - 1, lines[storageRow].count - 1)
        if leadCol > 0 && lines[storageRow][leadCol].width == 0 {
            leadCol -= 1
        }
        guard leadCol >= 0, leadCol < lines[storageRow].count else { return false }
        guard lines[storageRow][leadCol].character.unicodeScalars.last?.value == 0x200D else { return false }
        lines[storageRow][leadCol].character = TerminalUnicodeWidth.combine(scalar, onto: lines[storageRow][leadCol].character)
        return true
    }
}

// MARK: - Terminal Events & Snapshot

public enum TerminalEmulatorEvent: Equatable, Sendable {
    case shellReady
    case commandStarted
    case commandFinished(exitCode: Int)
    case cwdChanged(String)
    case pathChanged(String)
    case aliasesUpdated([String])
    case titleChanged(String)
    case alternateScreenChanged(Bool)
    case deviceResponse(String)
}

// MARK: - Command Formatting & Shell Completion Token Helpers

public enum TerminalCommandFormatter {
    /// bracketed paste で送る文字列。本文の ESC を残すと終端シーケンスを偽装して
    /// 貼り付けの外へ抜け、そのままコマンドが実行されるため取り除く。
    public static func bracketedPaste(_ text: String) -> String {
        "\u{1B}[200~" + text.replacingOccurrences(of: "\u{1B}", with: "") + "\u{1B}[201~"
    }

    /// Formats a command string for PTY submission.
    /// Single-line commands are sent directly; multi-line commands (entered via `Shift+Enter`)
    /// are wrapped in a current-shell `{ ... }` group so `preexec`/`precmd` (`OSC 633;C`/`D`)
    /// fire once for the entire block while preserving `cd`, exports, aliases, and heredocs.
    public static func payload(for rawCommand: String) -> String {
        let normalized = rawCommand.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var trimmedEnd = normalized
        while trimmedEnd.last == "\n" {
            trimmedEnd.removeLast()
        }
        guard trimmedEnd.contains("\n") else {
            return trimmedEnd + "\n"
        }
        return "{\n" + trimmedEnd + "\n}\n"
    }
}

public enum TerminalCompletionHelper {
    /// Finds the start index of the active completion token and whether it is in command position.
    /// Respects backslash-escaped spaces (e.g. `cd Application\ Sup`) so path completion continues seamlessly.
    public static func parseActiveToken(in input: String) -> (tokenStart: String.Index, isCommandPosition: Bool) {
        var tokenStart = input.startIndex
        var idx = input.startIndex
        var escaped = false

        while idx < input.endIndex {
            let ch = input[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == " " || ch == "\t" {
                tokenStart = input.index(after: idx)
            }
            idx = input.index(after: idx)
        }

        if tokenStart == input.startIndex {
            return (tokenStart, true)
        }

        let before = input[..<tokenStart].trimmingCharacters(in: .whitespaces)
        let isCommandPos = before.isEmpty
            || before.hasSuffix("|")
            || before.hasSuffix("&&")
            || before.hasSuffix("||")
            || before.hasSuffix(";")
        return (tokenStart, isCommandPos)
    }

    /// Removes shell backslash escapes from a path token before filesystem lookup.
    public static func unescapeShellPath(_ token: String) -> String {
        var out = ""
        out.reserveCapacity(token.count)
        var escaped = false
        for ch in token {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        if escaped {
            out.append("\\")
        }
        return out
    }

    /// Escapes spaces and shell metacharacters in a completed path component while preserving `/` and leading `~`.
    public static func escapeShellPath(_ path: String) -> String {
        var out = ""
        out.reserveCapacity(path.count + 4)
        let special: Set<Character> = [
            " ", "\t", "\\", "\"", "'", "(", ")", "[", "]", "{", "}",
            "&", ";", "$", "*", "?", "<", ">", "|", "`", "#", "!"
        ]
        for ch in path {
            if special.contains(ch) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }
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

// MARK: - Unicode Display Width (ASCII fast-path + East Asian Wide / Emoji / Combining)

public enum TerminalUnicodeWidth {
    /// Returns `true` for non-control combining marks, macOS NFD voiced sound marks, variation selectors, ZWJ, and emoji skin-tone modifiers.
    public static func isCombiningOrZeroWidth(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v < 0x80 { return false }
        return (0x0300...0x036F).contains(v)
            || (0x1AB0...0x1AFF).contains(v)
            || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v)
            || v == 0x3099 || v == 0x309A // macOS NFD combining dakuten / handakuten
            || (0xFE00...0xFE0F).contains(v)
            || (0xFE20...0xFE2F).contains(v)
            || (0xE0100...0xE01EF).contains(v)
            || (0x1F3FB...0x1F3FF).contains(v) // Emoji Fitzpatrick skin-tone modifiers
            || v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF
    }

    /// Combines a trailing scalar onto an existing grapheme cluster when valid.
    public static func combine(_ scalar: UnicodeScalar, onto base: Character) -> Character {
        var combined = String(base)
        combined.unicodeScalars.append(scalar)
        if combined.count == 1, let first = combined.first {
            return first
        }
        return base
    }

    public static func displayWidth(of scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        if v < 0x20 || v == 0x7F { return 0 }
        if v < 0x7F { return 1 }

        if isCombiningOrZeroWidth(scalar) {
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

        // Split top-level `;` parameters first so ISO-8613-6 colon sub-parameters
        // (e.g. `38:2::r:g:b`, `38:5:n`, `4:3`) stay grouped and never leak into subsequent codes.
        let tokens = body.split(separator: ";", omittingEmptySubsequences: false)
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            if token.contains(":") {
                applyColonSGRToken(token)
                i += 1
                continue
            }

            let code = token.isEmpty ? 0 : (Int(token) ?? 0)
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
                if let (color, consumed) = parseSemicolonExtendedColor(tokens, startIndex: i) {
                    currentStyle.foreground = color
                    i += consumed
                }
            case 39:
                currentStyle.foreground = .defaultForeground
            case 40...47:
                currentStyle.background = .ansi(UInt8(code - 40))
            case 48:
                if let (color, consumed) = parseSemicolonExtendedColor(tokens, startIndex: i) {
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

    private func applyColonSGRToken(_ token: Substring) {
        let sub = token.split(separator: ":", omittingEmptySubsequences: false).map { part in
            part.isEmpty ? nil : Int(part)
        }
        guard let head = sub.first ?? nil else { return }

        switch head {
        case 4: // Underline style (4:0 = off, 4:1..4:5 = single/double/curly/dotted/dashed)
            let styleCode = (sub.count > 1 ? sub[1] : nil) ?? 1
            currentStyle.underline = styleCode != 0
        case 38, 48:
            guard sub.count >= 2, let mode = sub[1] else { return }
            let color: TerminalColor?
            if mode == 5, sub.count >= 3 {
                let idx = UInt8(max(0, min(255, sub[2] ?? 0)))
                color = .ansi(idx)
            } else if mode == 2 {
                if sub.count >= 6 {
                    // ISO-8613-6 standard form: `38:2:<colorspace>:r:g:b` (e.g. `38:2::255:128:64`)
                    let r = UInt8(max(0, min(255, sub[3] ?? 0)))
                    let g = UInt8(max(0, min(255, sub[4] ?? 0)))
                    let b = UInt8(max(0, min(255, sub[5] ?? 0)))
                    color = .rgb(r, g, b)
                } else if sub.count == 5 {
                    // Short colon form without colorspace slot: `38:2:r:g:b`
                    let r = UInt8(max(0, min(255, sub[2] ?? 0)))
                    let g = UInt8(max(0, min(255, sub[3] ?? 0)))
                    let b = UInt8(max(0, min(255, sub[4] ?? 0)))
                    color = .rgb(r, g, b)
                } else {
                    color = nil
                }
            } else {
                color = nil
            }
            if let color {
                if head == 38 {
                    currentStyle.foreground = color
                } else {
                    currentStyle.background = color
                }
            }
        default:
            break
        }
    }

    private func parseSemicolonExtendedColor(_ tokens: [Substring], startIndex i: Int) -> (TerminalColor, Int)? {
        guard i + 1 < tokens.count else { return nil }
        let mode = Int(tokens[i + 1]) ?? -1
        if mode == 5, i + 2 < tokens.count {
            let idx = UInt8(max(0, min(255, Int(tokens[i + 2]) ?? 0)))
            return (.ansi(idx), 2)
        }
        if mode == 2, i + 4 < tokens.count {
            let r = UInt8(max(0, min(255, Int(tokens[i + 2]) ?? 0)))
            let g = UInt8(max(0, min(255, Int(tokens[i + 3]) ?? 0)))
            let b = UInt8(max(0, min(255, Int(tokens[i + 4]) ?? 0)))
            return (.rgb(r, g, b), 4)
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
            if oscBuffer.count < 32_768 {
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
        } else if body.hasPrefix("P;Path=") {
            let pathEnv = String(body.dropFirst("P;Path=".count))
            if !pathEnv.isEmpty {
                emit(.pathChanged(pathEnv))
            }
        } else if body.hasPrefix("P;Aliases=") {
            let raw = body.dropFirst("P;Aliases=".count)
            let aliases = raw.split(separator: ",").map(String.init).filter { !$0.isEmpty }
            emit(.aliasesUpdated(aliases))
        }
    }

    // MARK: - Grid Operations

    @inline(__always)
    private func mutateActiveGrid(_ body: (inout [[TerminalCell]]) -> Void) {
        if isAltScreen {
            body(&alternateGrid)
        } else {
            body(&primaryGrid)
        }
    }

    private func putScalar(_ scalar: UnicodeScalar) {
        if !isAltScreen {
            activeBlockBuffer?.writeScalar(scalar, style: currentStyle)
        }

        if TerminalUnicodeWidth.isCombiningOrZeroWidth(scalar) {
            appendCombiningScalarToGrid(scalar)
            return
        }

        let width = TerminalUnicodeWidth.displayWidth(of: scalar)
        guard width > 0 else { return }

        if appendIfGridZWJContinuation(scalar) {
            return
        }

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

    private func appendCombiningScalarToGrid(_ scalar: UnicodeScalar) {
        let targetCol: Int
        if pendingWrap {
            targetCol = cols - 1
        } else if cursorCol > 0 {
            targetCol = cursorCol - 1
        } else {
            return
        }
        mutateActiveGrid { g in
            guard cursorRow >= 0 && cursorRow < rows && targetCol >= 0 && targetCol < cols else { return }
            var leadCol = targetCol
            if leadCol > 0 && g[cursorRow][leadCol].width == 0 {
                leadCol -= 1
            }
            g[cursorRow][leadCol].character = TerminalUnicodeWidth.combine(scalar, onto: g[cursorRow][leadCol].character)
        }
    }

    private func appendIfGridZWJContinuation(_ scalar: UnicodeScalar) -> Bool {
        let targetCol: Int
        if pendingWrap {
            targetCol = cols - 1
        } else if cursorCol > 0 {
            targetCol = cursorCol - 1
        } else {
            return false
        }
        var didCombine = false
        mutateActiveGrid { g in
            guard cursorRow >= 0 && cursorRow < rows && targetCol >= 0 && targetCol < cols else { return }
            var leadCol = targetCol
            if leadCol > 0 && g[cursorRow][leadCol].width == 0 {
                leadCol -= 1
            }
            if g[cursorRow][leadCol].character.unicodeScalars.last?.value == 0x200D {
                g[cursorRow][leadCol].character = TerminalUnicodeWidth.combine(scalar, onto: g[cursorRow][leadCol].character)
                didCombine = true
            }
        }
        return didCombine
    }

    private func clearWideOverlap(row: Int, col: Int) {
        guard row >= 0 && row < rows && col >= 0 && col < cols else { return }
        mutateActiveGrid { g in
            let existing = g[row][col]
            if existing.width == 0 && col > 0 {
                g[row][col - 1] = .blank
            } else if existing.width == 2 && col + 1 < cols {
                g[row][col + 1] = .blank
            }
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

        let blankRow = Self.makeBlankRow(cols: cols, style: eraseStyle())
        mutateActiveGrid { g in
            if bottom - top + 1 > n {
                for r in top...(bottom - n) {
                    g[r] = g[r + n]
                }
            }
            for r in (bottom - n + 1)...bottom {
                g[r] = blankRow
            }
        }
    }

    private func scrollDown(count: Int) {
        let top = max(0, min(scrollTop, rows - 1))
        let bottom = max(top, min(scrollBottom, rows - 1))
        let regionHeight = bottom - top + 1
        let n = min(count, regionHeight)
        guard n > 0 else { return }

        let blankRow = Self.makeBlankRow(cols: cols, style: eraseStyle())
        mutateActiveGrid { g in
            if bottom - top + 1 > n {
                for r in stride(from: bottom, through: top + n, by: -1) {
                    g[r] = g[r - n]
                }
            }
            for r in top..<(top + n) {
                g[r] = blankRow
            }
        }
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

    /// Clears both halves of a wide character ONLY when `col` sits on its trailing continuation cell (`width == 0`),
    /// preventing orphaned continuation cells without damaging intact wide characters starting at `col`.
    private func splitWideBoundary(in g: inout [[TerminalCell]], row: Int, col: Int, blank: TerminalCell) {
        guard row >= 0 && row < rows && col >= 0 && col < cols else { return }
        if g[row][col].width == 0 {
            g[row][col] = blank
            if col > 0 {
                g[row][col - 1] = blank
            }
        }
    }

    private func insertCharacters(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        let row = cursorRow
        let col = cursorCol
        let totalCols = cols
        mutateActiveGrid { g in
            splitWideBoundary(in: &g, row: row, col: col, blank: blank)
            for c in stride(from: totalCols - 1, through: col + n, by: -1) {
                g[row][c] = g[row][c - n]
            }
            for c in col..<(col + n) {
                g[row][c] = blank
            }
            if totalCols > 0 && g[row][totalCols - 1].width == 2 {
                g[row][totalCols - 1] = blank
            }
        }
    }

    private func deleteCharacters(count: Int) {
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        let row = cursorRow
        let col = cursorCol
        let totalCols = cols
        mutateActiveGrid { g in
            splitWideBoundary(in: &g, row: row, col: col, blank: blank)
            if col + n < totalCols {
                splitWideBoundary(in: &g, row: row, col: col + n, blank: blank)
            }
            for c in col..<(totalCols - n) {
                g[row][c] = g[row][c + n]
            }
            for c in (totalCols - n)..<totalCols {
                g[row][c] = blank
            }
        }
    }

    private func eraseCharacters(count: Int) {
        let end = min(cols, cursorCol + count)
        let blank = TerminalCell(character: " ", style: eraseStyle(), width: 1)
        let row = cursorRow
        let col = cursorCol
        mutateActiveGrid { g in
            splitWideBoundary(in: &g, row: row, col: col, blank: blank)
            if end < cols {
                splitWideBoundary(in: &g, row: row, col: end, blank: blank)
            }
            for c in col..<end {
                g[row][c] = blank
            }
        }
    }

    private func eraseLine(mode: Int) {
        let style = eraseStyle()
        let blank = TerminalCell(character: " ", style: style, width: 1)
        let row = cursorRow
        let col = cursorCol
        let totalCols = cols
        mutateActiveGrid { g in
            switch mode {
            case 0:
                splitWideBoundary(in: &g, row: row, col: col, blank: blank)
                for c in col..<totalCols { g[row][c] = blank }
            case 1:
                let end = min(col + 1, totalCols)
                if end < totalCols {
                    splitWideBoundary(in: &g, row: row, col: end, blank: blank)
                }
                for c in 0..<end { g[row][c] = blank }
            case 2:
                g[row] = Self.makeBlankRow(cols: totalCols, style: style)
            default:
                break
            }
        }
    }

    private func eraseDisplay(mode: Int) {
        let style = eraseStyle()
        let blank = TerminalCell(character: " ", style: style, width: 1)
        let blankRow = Self.makeBlankRow(cols: cols, style: style)
        let row = cursorRow
        let col = cursorCol
        let totalCols = cols
        let totalRows = rows
        mutateActiveGrid { g in
            switch mode {
            case 0:
                splitWideBoundary(in: &g, row: row, col: col, blank: blank)
                for c in col..<totalCols { g[row][c] = blank }
                if row + 1 < totalRows {
                    for r in (row + 1)..<totalRows { g[r] = blankRow }
                }
            case 1:
                if row > 0 {
                    for r in 0..<row { g[r] = blankRow }
                }
                let end = min(col + 1, totalCols)
                if end < totalCols {
                    splitWideBoundary(in: &g, row: row, col: end, blank: blank)
                }
                for c in 0..<end { g[row][c] = blank }
            case 2, 3:
                g = Self.makeGrid(cols: totalCols, rows: totalRows, style: style)
            default:
                break
            }
        }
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
