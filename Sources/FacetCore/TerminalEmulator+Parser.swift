import Foundation

extension TerminalEmulator {
    func feedBytes(_ bytes: UnsafeBufferPointer<UInt8>) {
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

        // `CSI < u`（キーボード拡張）や `CSI 2 SP @` のような未対応の形式は、
        // 終端の文字が同じ別の命令として実行しない。
        if let first = paramBody.utf8.first, (0x3C...0x3F).contains(first) { return }
        if paramBody.utf8.contains(where: { (0x20...0x2F).contains($0) }) { return }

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
        let cleaned = body.prefix { $0.isNumber || $0 == ";" }
        guard !cleaned.isEmpty else { return [] }
        return cleaned.split(separator: ";", omittingEmptySubsequences: false).map { part in
            // 桁あふれも含めて上限に丸める。位置へ足したときに整数があふれるとアプリごと落ちる。
            part.isEmpty ? nil : min(Int(part) ?? Self.maxCSIParameter, Self.maxCSIParameter)
        }
    }

    private static let maxCSIParameter = 65_535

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
}
