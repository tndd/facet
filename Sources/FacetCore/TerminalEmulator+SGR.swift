import Foundation

extension TerminalEmulator {
    // MARK: - SGR (Colors & Text Attributes)

    func applySGR(_ body: Substring) {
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
}
