import Foundation

extension TerminalEmulator {
    // MARK: - OSC Sequences (Shell Integration 633, Window Title, Color Queries)

    func handleOSCByte(_ byte: UInt8) {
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

    func dispatchOSC() {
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
}
