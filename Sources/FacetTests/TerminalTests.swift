import CTerminal
import Darwin
import FacetCore
import Foundation

func runTerminalTests() throws {
    try runShellSupportTests()
    runCSIRobustnessTests()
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

        // ISO-8613-6 colon-form TrueColor (38:2::r:g:b), 256-color (38:5:n), underline style (4:3), and italic SGR (3/23)
        let sgrEmu = TerminalEmulator(cols: 80, rows: 10)
        sgrEmu.activeBlockBuffer = TerminalBlockBuffer()
        sgrEmu.feed("\u{1B}[38:2::255:128:64;48:2:0:10:20:30;3;4:3mCOL\u{1B}[23;4:0mPLAIN\u{1B}[0m\r\n")
        sgrEmu.feed("\u{1B}[38:2:11:22:33;1mSHORT\u{1B}[0m \u{1B}[38:5:196mIDX\u{1B}[0m\r\n")
        let sgrLines = sgrEmu.activeBlockBuffer?.renderedLines() ?? []
        check(sgrLines.count == 2, "Colon SGR test produced 2 lines")
        if let colSpan = sgrLines.first?.first {
            check(colSpan.text == "COL", "Colon TrueColor text captured")
            check(colSpan.style.foreground == .rgb(255, 128, 64), "ISO colon-form 38:2::r:g:b preserves exact RGB without colorspace shift")
            check(colSpan.style.background == .rgb(10, 20, 30), "ISO colon-form 48:2:0:r:g:b preserves exact background RGB")
            check(colSpan.style.italic && colSpan.style.underline, "SGR 3 (italic) and 4:3 (curly underline) are parsed cleanly")
        }
        if let plainSpan = sgrLines.first?.dropFirst().first {
            check(plainSpan.text == "PLAIN" && !plainSpan.style.italic && !plainSpan.style.underline, "SGR 23 and 4:0 clear italic and underline")
        }
        if let shortSpan = sgrLines.dropFirst().first?.first {
            check(shortSpan.text == "SHORT" && shortSpan.style.foreground == .rgb(11, 22, 33) && shortSpan.style.bold, "Short colon 38:2:r:g:b followed by ;1m sets RGB and bold")
        }
        if let idxSpan = sgrLines.dropFirst().first?.last {
            check(idxSpan.text == "IDX" && idxSpan.style.foreground == .ansi(196), "Colon 38:5:196 sets 256-color ANSI index")
        }

        // Unicode combining marks: macOS NFD dakuten (U+3099), acute accent (U+0301), and emoji ZWJ
        let uniEmu = TerminalEmulator(cols: 40, rows: 6)
        uniEmu.activeBlockBuffer = TerminalBlockBuffer()
        uniEmu.feed("か\u{3099}e\u{0301}\u{1F468}\u{200D}\u{1F469}A\r\n")
        uniEmu.feed("日本\tX\r\n")
        let uniSnap = uniEmu.snapshot()
        check(uniSnap.grid[0][0].character == "が" && uniSnap.grid[0][0].width == 2 && uniSnap.grid[0][1].width == 0, "NFD か+U+3099 combines into single width-2 cell in grid")
        check(uniSnap.grid[0][2].character == "é" && uniSnap.grid[0][2].width == 1, "Latin e+U+0301 combines into single width-1 cell in grid")
        check(uniSnap.grid[0][3].character == "\u{1F468}\u{200D}\u{1F469}" && uniSnap.grid[0][3].width == 2, "ZWJ emoji sequence combines into single cell in grid")
        check(uniSnap.grid[0][5].character == "A", "ASCII character after combined NFD/accent/ZWJ lands at exact column 5")
        let uniBlockText = uniEmu.activeBlockBuffer?.plainText() ?? ""
        let uniBlockLines = uniBlockText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        check(uniBlockLines.first == "がé\u{1F468}\u{200D}\u{1F469}A", "Block buffer preserves NFD dakuten, combining accent, and ZWJ emoji without dropping scalars")
        check(uniBlockLines.count == 2 && uniBlockLines[1] == "日本    X", "Block buffer tab stop accounts for width-2 CJK cells (col 4 -> tab to col 8)")

        // TerminalBlockBuffer compaction beyond maxLines (1500)
        var bigBuf = TerminalBlockBuffer()
        for lineNo in 1...2200 {
            for sc in "L\(lineNo)".unicodeScalars {
                bigBuf.writeScalar(sc, style: .default)
            }
            bigBuf.lineFeed()
        }
        let bigLines = bigBuf.renderedLines()
        check(bigBuf.truncatedLineCount == 701, "Block buffer tracks exact truncated line count past maxLines")
        check(bigLines.count == TerminalBlockBuffer.maxLines - 1, "Block buffer retains trailing lines after headIndex compaction")
        check(bigLines.first?.map(\.text).joined() == "L702" && bigLines.last?.map(\.text).joined() == "L2200", "Compacted block buffer preserves exact first and last retained lines")

        // OSC 633 Path & Aliases shell integration events
        var shellEvents: [TerminalEmulatorEvent] = []
        let shellEmu = TerminalEmulator(cols: 80, rows: 10)
        shellEmu.onEvent = { shellEvents.append($0) }
        shellEmu.feed("\u{1B}]633;P;Path=/opt/homebrew/bin:/usr/bin\u{07}\u{1B}]633;P;Aliases=la,ll,g\u{07}")
        check(shellEvents.contains(.pathChanged("/opt/homebrew/bin:/usr/bin")), "OSC 633;P;Path emits pathChanged")
        check(shellEvents.contains(.aliasesUpdated(["la", "ll", "g"])), "OSC 633;P;Aliases emits aliasesUpdated")

        // Multiline command formatter & shell completion escaping helpers
        check(TerminalCommandFormatter.payload(for: "ls -la") == "ls -la\n", "Single-line command is sent directly")
        check(TerminalCommandFormatter.payload(for: "echo 1\necho 2\n") == "{\necho 1\necho 2\n}\n", "Multiline command wraps cleanly in current-shell group")

        let tok1 = TerminalCompletionHelper.parseActiveToken(in: "cd Application\\ Sup")
        check(!tok1.isCommandPosition && String("cd Application\\ Sup"[tok1.tokenStart...]) == "Application\\ Sup", "Token parser preserves backslash-escaped space inside path token")
        check(TerminalCompletionHelper.unescapeShellPath("Application\\ Support/") == "Application Support/", "unescapeShellPath decodes backslash-escaped spaces")
        check(TerminalCompletionHelper.escapeShellPath("Application Support/") == "Application\\ Support/", "escapeShellPath escapes spaces while preserving slash")
    }

    // Real PTY spawn & clean teardown via CTerminal (single-line + multiline group command)
    do {
        var fd: Int32 = -1
        var pid: pid_t = -1
        let shell = "/bin/zsh"
        let multiScript = """
        __facet_precmd() { printf '\\033]633;D;%d\\007' "$?"; }
        precmd_functions=(__facet_precmd)
        """ + "\n" + TerminalCommandFormatter.payload(for: "echo multi_one\necho multi_two")
        // macOS は子が終了するとき PTY の未読出力を約0.6秒しか待たずに捨てる。
        // 読み取りが遅れても出力が残るよう、実アプリの常駐シェルと同じく子は入力待ちで残す。
        let argv = [shell, "-f", "-c", multiScript + "printf '\\033]633;D;0\\007'; read -r _"]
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
            var finishCount = 0
            var finishedCode: Int?
            emu.onEvent = { ev in
                if case .commandFinished(let code) = ev {
                    finishCount += 1
                    finishedCode = code
                }
            }

            // 完了を受け取った時点で抜けるので、締め切りは高負荷時の起動遅れに備えた上限。
            let deadline = Date().addingTimeInterval(10.0)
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
            check(finishedCode == 0 && finishCount == 1, "Real PTY multiline group delivers single OSC 633;D;0")
            check(emu.activeBlockBuffer?.plainText() == "multi_one\nmulti_two", "Real PTY multiline group captures all lines in one block")
            Darwin.close(fd)
            _ = facet_pty_terminate_group(pid)
            facet_pty_force_kill_group(pid)
        }
    }

    // Wide-character boundary preservation in ICH (insert), DCH (delete), and ECH (erase)
    do {
        // 1. Delete 1 char before a wide character ('Bあ'): 'あ' must remain intact (width 2 + width 0).
        let emuDch = TerminalEmulator(cols: 10, rows: 2)
        emuDch.feed(Data("BあZ\u{1B}[1;1H\u{1B}[1P".utf8))
        let rowDch = emuDch.snapshot().grid[0]
        check(rowDch[0].character == "あ" && rowDch[0].width == 2 && rowDch[1].width == 0 && rowDch[2].character == "Z",
              "DCH deleting cell before wide char keeps wide char pair intact")

        // 2. Insert 1 char at the start of a wide character ('あ'): shifted wide char must remain intact.
        let emuIch = TerminalEmulator(cols: 10, rows: 2)
        emuIch.feed(Data("あZ\u{1B}[1;1H\u{1B}[1@".utf8))
        let rowIch = emuIch.snapshot().grid[0]
        check(rowIch[0].character == " " && rowIch[1].character == "あ" && rowIch[1].width == 2 && rowIch[2].width == 0 && rowIch[3].character == "Z",
              "ICH inserting before wide char shifts intact wide char pair without breaking continuation cell")

        // 3. Insert 1 char at the trailing continuation cell (col 1 of 'あ'): no orphaned width==0 cell remains.
        let emuIchMid = TerminalEmulator(cols: 10, rows: 2)
        emuIchMid.feed(Data("あZ\u{1B}[1;2H\u{1B}[1@".utf8))
        let rowIchMid = emuIchMid.snapshot().grid[0]
        check(!rowIchMid.contains(where: { $0.width == 0 }),
              "ICH splitting a wide char leaves no orphaned width==0 continuation cell")

        // 4. Erase 1 char right before a wide character ('Bあ'): 'あ' outside erased span stays intact.
        let emuEch = TerminalEmulator(cols: 10, rows: 2)
        emuEch.feed(Data("Bあ\u{1B}[1;1H\u{1B}[1X".utf8))
        let rowEch = emuEch.snapshot().grid[0]
        check(rowEch[0].character == " " && rowEch[1].character == "あ" && rowEch[1].width == 2 && rowEch[2].width == 0,
              "ECH erasing cell immediately before wide char preserves the adjacent wide char")
    }
}

private func runCSIRobustnessTests() {
    for final in ["A", "B", "C", "D", "E", "F", "G", "H", "L", "M", "P", "S", "T", "X", "@", "d", "r"] {
        let emu = TerminalEmulator(cols: 20, rows: 5)
        emu.feed("\u{1B}[2;3Hab\u{1B}[9223372036854775807\(final)\u{1B}[99999999999999999999;9223372036854775807\(final)z")
        let snap = emu.snapshot()
        check((0..<snap.rows).contains(snap.cursorRow) && (0..<snap.cols).contains(snap.cursorCol), "Huge CSI \(final) parameter stays in bounds")
    }
    let keyboard = TerminalEmulator(cols: 20, rows: 5)
    keyboard.feed("\u{1B}[2;3H\u{1B}7\u{1B}[4;8H\u{1B}[<1u\u{1B}[=1;1u\u{1B}[>1u\u{1B}[?u")
    check(keyboard.snapshot().cursorRow == 3 && keyboard.snapshot().cursorCol == 7, "Keyboard protocol sequences do not restore the cursor")
    keyboard.feed("\u{1B}[u")
    check(keyboard.snapshot().cursorRow == 1 && keyboard.snapshot().cursorCol == 2, "Plain CSI u still restores the cursor")
    let shift = TerminalEmulator(cols: 20, rows: 5)
    shift.feed("abc\u{1B}[1;1H\u{1B}[2 @")
    check(String(shift.snapshot().grid[0].prefix(3).map(\.character)) == "abc", "CSI with intermediate bytes is not run as another command")
}

func runShellSupportTests() throws {
    check(TerminalCommandFormatter.bracketedPaste("a\u{1B}[201~\nrm x\n")
          == "\u{1B}[200~a[201~\nrm x\n\u{1B}[201~", "貼り付けの終端を本文で偽装できない")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("facet-shell-\(UUID().uuidString)")
    try fm.createDirectory(at: root.appendingPathComponent("moved"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    // .zshenv が ZDOTDIR を変えても、移動先の設定と統合の両方が読まれる。
    try "export ZDOTDIR=\"\(root.path)/moved\"\n".write(to: root.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
    try "export FACET_TEST_MARK=moved\n".write(to: root.appendingPathComponent("moved/.zshrc"), atomically: true, encoding: .utf8)
    let spec = ShellIntegrationBootstrap.makeLaunchSpec(shellPath: "/bin/zsh", environment: ["ZDOTDIR": root.path])
    defer { spec.removeTemporaryFiles() }
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-i", "-c", "echo mark=$FACET_TEST_MARK; whence -w __facet_precmd"]
    process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"].merging(spec.extraEnv) { _, new in new }
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    check(text.contains("mark=moved") && text.contains("__facet_precmd: function"), "ZDOTDIR 変更後も統合を維持")

    try Data().write(to: root.appendingPathComponent("alpha one.txt"))
    try fm.createDirectory(at: root.appendingPathComponent("alpha dir"), withIntermediateDirectories: true)
    let paths = TerminalCompleter.completions(for: "cat al", cwd: root.path, commandNames: [])
    check(paths.commonInput == "cat alpha\\ " && paths.candidates.count == 2, "空白を含むパスの共通部分を補完")
    let commands = TerminalCompleter.completions(for: "ec", cwd: root.path, commandNames: ["echo", "ed"])
    check(commands.commonInput == "echo", "一意なコマンドを補完")

    try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try "ref: refs/heads/feature/x\n".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    check(TerminalCompleter.gitBranch(in: root.appendingPathComponent("moved").path) == "feature/x", "親を辿ってブランチを検出")
}
