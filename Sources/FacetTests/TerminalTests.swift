import CTerminal
import Darwin
import FacetCore
import Foundation

func runTerminalTests() throws {
    // 10. Quick Terminal: prefix parsing, config defaults/clamping, VT100/xterm + OSC 633 emulator, real PTY roundtrip
    do {
        let qTermEmpty = ParsedLauncherQuery.parse("t ")
        check(qTermEmpty.mode == .terminal && qTermEmpty.term == "" && qTermEmpty.explicitPrefix, "Leading 't ' enters terminal mode with empty input")

        let qTermCmd = ParsedLauncherQuery.parse("t git status")
        check(qTermCmd.mode == .terminal && qTermCmd.term == "git status" && qTermCmd.explicitPrefix, "Leading 't ' preserves trailing command")

        let qTermUpper = ParsedLauncherQuery.parse("T ls -la")
        check(qTermUpper.mode == .terminal && qTermUpper.term == "ls -la" && qTermUpper.explicitPrefix, "Uppercase 'T ' also enters terminal mode")

        let qWordTerminal = ParsedLauncherQuery.parse("terminal")
        check(qWordTerminal.mode == .all && qWordTerminal.term == "terminal", "Word 'terminal' without space stays in .all mode")

        let qSingleT = ParsedLauncherQuery.parse("t")
        check(qSingleT.mode == .all && qSingleT.term == "t", "Bare 't' without space stays in .all mode")

        let qForced = ParsedLauncherQuery.parse("  echo hi  ", forcedMode: .terminal)
        check(qForced.mode == .terminal && qForced.term == "  echo hi  ", "Forced terminal mode preserves raw spacing")

        // Config backward compatibility & clamping
        let legacyJSON = #"{"enabled":true}"#.data(using: .utf8)!
        let decodedDefault = try JSONDecoder().decode(LauncherConfig.self, from: legacyJSON)
        check(abs(decodedDefault.terminalWidth - 820) < 0.01 && abs(decodedDefault.terminalHeight - 520) < 0.01, "LauncherConfig defaults terminal size to 820x520")

        let extremeJSON = #"{"terminalWidth":120,"terminalHeight":5000}"#.data(using: .utf8)!
        let decodedExtreme = try JSONDecoder().decode(LauncherConfig.self, from: extremeJSON)
        check(abs(decodedExtreme.terminalWidth - 540) < 0.01 && abs(decodedExtreme.terminalHeight - 960) < 0.01, "LauncherConfig clamps terminal dimensions safely")
    }

    // TerminalEmulator: SGR colors, CR overwrite, OSC 633, Alternate Screen, split UTF-8 CJK, DSR/OSC color responses
    do {
        let emu = TerminalEmulator(cols: 40, rows: 10)
        var events: [TerminalEmulatorEvent] = []
        emu.onEvent = { events.append($0) }

        emu.activeBlockBuffer = TerminalBlockBuffer()
        emu.feed("\u{1B}]633;C\u{07}")
        emu.feed("\u{1B}[1;32mOK\u{1B}[0m plain\r\n")
        emu.feed("progress 10%\rprogress 100%\u{1B}[K\r\n")
        emu.feed("\u{1B}[38;5;196m256c\u{1B}[0m \u{1B}[38;2;10;20;30mrgb\u{1B}[0m\r\n")
        emu.feed("\u{1B}]633;D;0\u{07}\u{1B}]633;P;Cwd=/tmp/demo\u{07}\u{1B}]633;A\u{07}")

        check(events.contains(.commandStarted), "OSC 633;C emits commandStarted")
        check(events.contains(.commandFinished(exitCode: 0)), "OSC 633;D;0 emits commandFinished(0)")
        check(events.contains(.cwdChanged("/tmp/demo")), "OSC 633;P;Cwd emits cwdChanged")
        check(events.contains(.shellReady), "OSC 633;A emits shellReady")

        let rendered = emu.activeBlockBuffer?.renderedLines() ?? []
        check(rendered.count == 3, "Block buffer captures 3 output lines")
        check(rendered[0].first?.text == "OK" && rendered[0].first?.style.bold == true && rendered[0].first?.style.foreground == .ansi(2), "Block buffer parses bold green ANSI span")
        check(rendered[1].map(\.text).joined() == "progress 100%", "Block buffer applies CR overwrite cleanly")
        check(rendered[2].contains(where: { $0.text == "256c" && $0.style.foreground == .ansi(196) }), "Block buffer parses 256-color SGR")
        check(rendered[2].contains(where: { $0.text == "rgb" && $0.style.foreground == .rgb(10, 20, 30) }), "Block buffer parses 24-bit TrueColor SGR")

        // Alternate screen isolation (vim / less simulation)
        emu.activeBlockBuffer = TerminalBlockBuffer()
        emu.feed("before-alt\r\n")
        emu.feed("\u{1B}[?1049h\u{1B}[?1h\u{1B}[2;5H\u{1B}[7mVIM STATUS\u{1B}[0m")
        let altSnap = emu.snapshot()
        check(altSnap.isAlternateScreen && altSnap.applicationCursorKeys, "CSI ?1049h and ?1h activate alternate screen and DECCKM")
        check(altSnap.grid[1][4].character == "V" && altSnap.grid[1][4].style.inverse == true, "CUP positions inverted text accurately on alternate screen")

        emu.feed("\u{1B}[?1l\u{1B}[?1049l")
        let postSnap = emu.snapshot()
        check(!postSnap.isAlternateScreen && !postSnap.applicationCursorKeys, "CSI ?1049l exits alternate screen and restores primary grid")
        check(emu.activeBlockBuffer?.plainText() == "before-alt", "Alternate screen output does not pollute Warp block buffer")

        // Split UTF-8 Japanese wide-character streaming
        let jpEmu = TerminalEmulator(cols: 20, rows: 5)
        let jpBytes = Array("日本語A".utf8)
        for b in jpBytes {
            jpEmu.feed(Data([b]))
        }
        let jpSnap = jpEmu.snapshot()
        check(jpSnap.grid[0][0].character == "日" && jpSnap.grid[0][0].width == 2 && jpSnap.grid[0][1].width == 0, "Split UTF-8 CJK char occupies 2 grid cells with continuation cell")
        check(jpSnap.grid[0][6].character == "A" && jpSnap.grid[0][6].width == 1, "ASCII char after 3 wide CJK chars lands at column 6")

        // Scroll region + Reverse Index (used heavily by vim and less)
        let scrollEmu = TerminalEmulator(cols: 10, rows: 5)
        scrollEmu.feed("L1\r\nL2\r\nL3\r\nL4\r\nL5")
        scrollEmu.feed("\u{1B}[2;4r") // restrict scroll region to rows 2..4 (1-based) -> indices 1..3
        scrollEmu.feed("\u{1B}[2;1H\u{1B}M") // move to top of region and Reverse Index (scroll down inside region)
        scrollEmu.feed("NEW")
        let sSnap = scrollEmu.snapshot()
        check(sSnap.grid[0][0].character == "L" && sSnap.grid[0][1].character == "1", "Row above scroll region stays pinned")
        check(sSnap.grid[1][0].character == "N" && sSnap.grid[2][1].character == "2", "Reverse Index scrolls lines down inside scroll region")
        check(sSnap.grid[4][0].character == "L" && sSnap.grid[4][1].character == "5", "Row below scroll region stays pinned")

        // Device status & OSC 11 color responses (prevents vim startup delay)
        var responses: [String] = []
        let respEmu = TerminalEmulator(cols: 80, rows: 24)
        respEmu.isDarkAppearance = true
        respEmu.onEvent = { ev in
            if case .deviceResponse(let r) = ev { responses.append(r) }
        }
        respEmu.feed("\u{1B}[4;7H\u{1B}[6n\u{1B}]11;?\u{07}")
        check(responses.contains("\u{1B}[4;7R"), "DSR 6n responds with 1-based cursor coordinates")
        check(responses.contains(where: { $0.hasPrefix("\u{1B}]11;rgb:") }), "OSC 11 query responds with theme background color")
    }

    // Real PTY spawn & clean teardown via CTerminal
    do {
        var fd: Int32 = -1
        var pid: pid_t = -1
        let shell = "/bin/zsh"
        let argv = [shell, "-f", "-c", "printf '\\033]633;C\\007hello_pty\\r\\n\\033]633;D;0\\007'"]
        let env = ["TERM=xterm-256color", "LANG=en_US.UTF-8"]

        let cArgv: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup($0) } + [nil]
        defer {
            for p in cArgv where p != nil { free(p) }
            for p in cEnv where p != nil { free(p) }
        }

        let rc = cArgv.withUnsafeBufferPointer { ab in
            cEnv.withUnsafeBufferPointer { eb in
                shell.withCString { cs in
                    "/tmp".withCString { cwd in
                        facet_pty_spawn(cs, ab.baseAddress!, eb.baseAddress!, cwd, 80, 24, &fd, &pid)
                    }
                }
            }
        }
        check(rc == 0 && fd >= 0 && pid > 0, "facet_pty_spawn launches real /bin/zsh inside PTY")

        if rc == 0 && fd >= 0 {
            let emu = TerminalEmulator(cols: 80, rows: 24)
            emu.activeBlockBuffer = TerminalBlockBuffer()
            var finishedCode: Int?
            emu.onEvent = { ev in
                if case .commandFinished(let code) = ev { finishedCode = code }
            }

            let deadline = Date().addingTimeInterval(2.0)
            var buf = [UInt8](repeating: 0, count: 4096)
            while Date() < deadline && finishedCode == nil {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&pfd, 1, 50) > 0 {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n > 0 {
                        emu.feed(Data(buf[0..<n]))
                    } else if n == 0 {
                        break
                    }
                }
            }
            check(finishedCode == 0, "Real PTY roundtrip delivers OSC 633;D;0")
            check(emu.activeBlockBuffer?.plainText() == "hello_pty", "Real PTY roundtrip captures exact command output")
            Darwin.close(fd)
            _ = facet_pty_terminate_group(pid)
            facet_pty_force_kill_group(pid)
        }
    }
}
