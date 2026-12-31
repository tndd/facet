import Foundation

extension TerminalEmulator {
    // MARK: - Grid Operations

    @inline(__always)
    private func mutateActiveGrid(_ body: (inout [[TerminalCell]]) -> Void) {
        if isAltScreen {
            body(&alternateGrid)
        } else {
            body(&primaryGrid)
        }
    }

    func putScalar(_ scalar: UnicodeScalar) {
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

    func lineFeed() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(count: 1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    func reverseIndex() {
        pendingWrap = false
        if cursorRow == scrollTop {
            scrollDown(count: 1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    func scrollUp(count: Int) {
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

    func scrollDown(count: Int) {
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

    func insertLines(count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let savedTop = scrollTop
        scrollTop = cursorRow
        scrollDown(count: count)
        scrollTop = savedTop
    }

    func deleteLines(count: Int) {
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

    func insertCharacters(count: Int) {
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

    func deleteCharacters(count: Int) {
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

    func eraseCharacters(count: Int) {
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

    func eraseLine(mode: Int) {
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

    func eraseDisplay(mode: Int) {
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

    func saveCursor() {
        let state = SavedCursorState(row: cursorRow, col: cursorCol, style: currentStyle, pendingWrap: pendingWrap)
        if isAltScreen {
            savedAlternateCursor = state
        } else {
            savedPrimaryCursor = state
        }
    }

    func restoreCursor() {
        let state = isAltScreen ? savedAlternateCursor : savedPrimaryCursor
        guard let state else { return }
        cursorRow = max(0, min(rows - 1, state.row))
        cursorCol = max(0, min(cols - 1, state.col))
        currentStyle = state.style
        pendingWrap = state.pendingWrap
    }

    func emit(_ event: TerminalEmulatorEvent) {
        onEvent?(event)
    }

    private static func makeBlankRow(cols: Int, style: TerminalStyle = .default) -> [TerminalCell] {
        Array(repeating: TerminalCell(character: " ", style: style, width: 1), count: cols)
    }

    static func makeGrid(cols: Int, rows: Int, style: TerminalStyle = .default) -> [[TerminalCell]] {
        Array(repeating: makeBlankRow(cols: cols, style: style), count: rows)
    }

    static func resizeGrid(_ grid: [[TerminalCell]], toCols newCols: Int, rows newRows: Int) -> [[TerminalCell]] {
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
