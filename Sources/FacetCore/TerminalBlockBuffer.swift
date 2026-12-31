import Foundation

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
