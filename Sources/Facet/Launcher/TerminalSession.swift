import AppKit
import FacetCore
import Foundation

/// Disposable PTY-backed shell session for the launcher's Quick Terminal (`t `).
/// Creates a fresh interactive login shell on start and tears down all child processes,
/// temporary ZDOTDIR files, history, and output buffers immediately upon termination.
@MainActor
final class TerminalSession: ObservableObject {
    @Published private(set) var blocks: [TerminalBlockModel] = []
    @Published private(set) var currentCwd: String = NSHomeDirectory()
    @Published private(set) var currentGitBranch: String?
    @Published private(set) var isShellReady: Bool = false
    @Published private(set) var isCommandRunning: Bool = false
    @Published private(set) var isAlternateScreen: Bool = false
    @Published var forceFullscreenView: Bool = false {
        didSet {
            if forceFullscreenView != oldValue {
                if forceFullscreenView {
                    screenRevision &+= 1
                }
                onFullscreenStateChanged?(isFullscreenTerminalActive)
            }
        }
    }
    @Published private(set) var terminalTitle: String = ""
    @Published private(set) var screenRevision: UInt64 = 0
    @Published private(set) var commandHistory: [String] = []
    @Published private(set) var lastError: String?

    var isFullscreenTerminalActive: Bool {
        isAlternateScreen || forceFullscreenView
    }

    var onRequestExit: (() -> Void)?
    var onFullscreenStateChanged: ((Bool) -> Void)?

    let emulator = TerminalEmulator(cols: 96, rows: 28)

    private var transport: PTYTransport?
    private var launchSpec: ShellLaunchSpec?
    private var pendingCommand: String?
    private var activeBlockID: UUID?
    /// 異常終了の記録を見せるために画面を残している状態。
    private(set) var hasShellExited = false
    private var hasReceivedInitialReady = false
    private var sessionGeneration: UInt64 = 0

    private var pendingUIWorkItem: DispatchWorkItem?
    private var pendingCommandScanWorkItem: DispatchWorkItem?
    private var needsBlockSync = false
    private var needsScreenSync = false
    private var cachedCommandNames: [String] = TerminalCompleter.shellBuiltins
    private var shellPathEnv: String = ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private var shellAliases: [String] = []
    private var commandScanGeneration: UInt64 = 0
    private var gitBranchGeneration: UInt64 = 0

    init() {
        emulator.onEvent = { [weak self] event in
            self?.handleEmulatorEvent(event)
        }
    }

    deinit {
        pendingCommandScanWorkItem?.cancel()
        // PTY と子プロセスは `PTYTransport.deinit` が回収する。
        launchSpec?.removeTemporaryFiles()
    }

    func start(initialDirectory: String? = nil, cols: Int = 96, rows: Int = 28, isDark: Bool = true) {
        terminate()

        sessionGeneration &+= 1
        let gen = sessionGeneration
        let startDir = initialDirectory ?? NSHomeDirectory()

        emulator.isDarkAppearance = isDark
        emulator.resize(cols: cols, rows: rows)
        emulator.reset()

        currentCwd = startDir
        currentGitBranch = nil
        refreshGitBranchAsync(for: startDir)
        isShellReady = false
        isCommandRunning = false
        isAlternateScreen = false
        forceFullscreenView = false
        terminalTitle = ""
        lastError = nil
        hasReceivedInitialReady = false
        pendingCommand = nil
        activeBlockID = nil
        hasShellExited = false
        shellAliases = []
        scheduleCommandNamesRefresh(delay: 0.12)

        let spec = ShellIntegrationBootstrap.makeLaunchSpec()
        launchSpec = spec

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Facet"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["LC_CTYPE"] == nil || env["LC_CTYPE"]?.isEmpty == true {
            env["LC_CTYPE"] = "UTF-8"
        }
        env.merge(spec.extraEnv) { _, new in new }

        transport = PTYTransport(
            shellPath: spec.shellPath,
            argv: spec.argv,
            environment: env,
            directory: startDir,
            cols: cols,
            rows: rows,
            onData: { [weak self] data in
                guard let self, self.sessionGeneration == gen else { return }
                self.consumePTYData(data)
            },
            onExit: { [weak self] status in
                guard let self, self.sessionGeneration == gen else { return }
                self.handleShellExited(status)
            }
        )
        guard transport != nil else {
            lastError = "シェルの起動に失敗しました"
            cleanupTempDir()
            return
        }

        // Fallback readiness in case a non-standard shell doesn't emit OSC 633;A
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.sessionGeneration == gen, !self.isShellReady else { return }
            self.isShellReady = true
            self.flushPendingCommandIfNeeded()
        }
    }

    func terminate() {
        sessionGeneration &+= 1
        pendingUIWorkItem?.cancel()
        pendingUIWorkItem = nil
        pendingCommandScanWorkItem?.cancel()
        pendingCommandScanWorkItem = nil
        needsBlockSync = false
        needsScreenSync = false

        transport?.terminate()
        transport = nil

        cleanupTempDir()

        blocks.removeAll()
        commandHistory.removeAll()
        emulator.activeBlockBuffer = nil
        emulator.reset()
        activeBlockID = nil
        hasShellExited = false
        pendingCommand = nil
        isShellReady = false
        isCommandRunning = false
        isAlternateScreen = false
        forceFullscreenView = false
        terminalTitle = ""
        hasReceivedInitialReady = false
        screenRevision &+= 1
    }

    func updateAppearance(isDark: Bool) {
        emulator.isDarkAppearance = isDark
    }

    func resize(cols: Int, rows: Int) {
        let clampedCols = max(20, min(400, cols))
        let clampedRows = max(6, min(160, rows))
        guard clampedCols != emulator.cols || clampedRows != emulator.rows else { return }
        emulator.resize(cols: clampedCols, rows: clampedRows)
        transport?.resize(cols: clampedCols, rows: clampedRows)
        screenRevision &+= 1
    }

    func clearBlocks() {
        blocks.removeAll()
        if isCommandRunning {
            activeBlockID = nil
            emulator.activeBlockBuffer = nil
        }
    }

    func toggleCollapse(blockID: UUID) {
        guard let idx = blocks.firstIndex(where: { $0.id == blockID }) else { return }
        blocks[idx].isCollapsed.toggle()
    }

    func executeCommand(_ rawCommand: String) {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed == "clear" {
            clearBlocks()
            return
        }
        if trimmed == "exit" || trimmed == "logout" || hasShellExited {
            onRequestExit?()
            return
        }

        if commandHistory.last != rawCommand {
            commandHistory.append(rawCommand)
        }

        let block = TerminalBlockModel(
            id: UUID(),
            command: rawCommand,
            cwd: currentCwd,
            startedAt: Date(),
            finishedAt: nil,
            exitCode: nil,
            isRunning: true,
            usedAlternateScreen: false,
            renderedLines: [],
            plainText: "",
            truncatedLineCount: 0
        )
        blocks.append(block)
        activeBlockID = block.id
        emulator.activeBlockBuffer = TerminalBlockBuffer()
        isCommandRunning = true

        if isShellReady {
            sendRawInput(TerminalCommandFormatter.payload(for: rawCommand))
        } else {
            pendingCommand = rawCommand
        }
    }

    func sendStdinLine(_ line: String) {
        sendRawInput(line + "\n")
    }

    func sendRawInput(_ text: String) {
        guard !text.isEmpty else { return }
        transport?.write(Data(text.utf8))
    }

    func sendPaste(_ text: String) {
        guard !text.isEmpty else { return }
        if emulator.bracketedPasteMode {
            sendRawInput(TerminalCommandFormatter.bracketedPaste(text))
        } else {
            sendRawInput(text)
        }
    }

    func sendControl(_ byte: UInt8) {
        transport?.write(Data([byte]))
    }

    func interrupt() {
        sendControl(0x03) // Ctrl+C (SIGINT)
    }

    /// Tab completion for commands (first token from login shell `$PATH` + aliases + builtins)
    /// and shell-escaped file/folder paths relative to `currentCwd`.
    func completions(for input: String) -> (tokenStart: String.Index, commonInput: String?, candidates: [TerminalCompletionCandidate]) {
        TerminalCompleter.completions(for: input, cwd: currentCwd, commandNames: cachedCommandNames)
    }

    private func scheduleCommandNamesRefresh(delay: TimeInterval = 0.06) {
        pendingCommandScanWorkItem?.cancel()
        commandScanGeneration &+= 1
        let gen = commandScanGeneration
        let pathEnv = shellPathEnv
        let aliases = shellAliases

        let work = DispatchWorkItem { [weak self] in
            guard self != nil else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let names = TerminalCompleter.commandNames(pathEnv: pathEnv, aliases: aliases)
                Task { @MainActor [weak self] in
                    guard let self, self.commandScanGeneration == gen else { return }
                    self.cachedCommandNames = names
                }
            }
        }
        pendingCommandScanWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshGitBranchAsync(for directory: String) {
        gitBranchGeneration &+= 1
        let gen = gitBranchGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let branch = TerminalCompleter.gitBranch(in: directory)
            Task { @MainActor [weak self] in
                guard let self, self.gitBranchGeneration == gen, self.currentCwd == directory else { return }
                if self.currentGitBranch != branch {
                    self.currentGitBranch = branch
                }
            }
        }
    }

    // MARK: - Output & Event Dispatch

    private func consumePTYData(_ data: Data) {
        emulator.feed(data)
        if isFullscreenTerminalActive {
            needsScreenSync = true
        }
        if activeBlockID != nil && !isAlternateScreen {
            needsBlockSync = true
        }
        if needsScreenSync || needsBlockSync {
            scheduleUIFlush()
        }
    }

    private func handleEmulatorEvent(_ event: TerminalEmulatorEvent) {
        switch event {
        case .shellReady:
            hasReceivedInitialReady = true
            if !isShellReady {
                isShellReady = true
                flushPendingCommandIfNeeded()
            }

        case .commandStarted:
            if activeBlockID != nil {
                isCommandRunning = true
            }

        case .commandFinished(let exitCode):
            guard hasReceivedInitialReady else {
                // Ignore the initial prompt marker emitted right after shell startup
                return
            }
            finishActiveBlock(exitCode: exitCode)

        case .cwdChanged(let path):
            if currentCwd != path {
                currentCwd = path
                refreshGitBranchAsync(for: path)
            }

        case .pathChanged(let pathEnv):
            if shellPathEnv != pathEnv {
                shellPathEnv = pathEnv
                scheduleCommandNamesRefresh()
            }

        case .aliasesUpdated(let aliases):
            if shellAliases != aliases {
                shellAliases = aliases
                scheduleCommandNamesRefresh()
            }

        case .titleChanged(let title):
            if terminalTitle != title {
                terminalTitle = title
            }

        case .alternateScreenChanged(let entered):
            isAlternateScreen = entered
            if entered {
                needsScreenSync = true
            }
            if entered, let activeID = activeBlockID,
               let idx = blocks.firstIndex(where: { $0.id == activeID }) {
                blocks[idx].usedAlternateScreen = true
            }
            flushUINow()
            onFullscreenStateChanged?(isFullscreenTerminalActive)

        case .deviceResponse(let response):
            sendRawInput(response)
        }
    }

    private func flushPendingCommandIfNeeded() {
        guard let cmd = pendingCommand else { return }
        pendingCommand = nil
        sendRawInput(TerminalCommandFormatter.payload(for: cmd))
    }

    private func finishActiveBlock(exitCode: Int?) {
        needsBlockSync = false
        syncActiveBlockFromBuffer(includePlainText: true)
        if let activeID = activeBlockID,
           let idx = blocks.firstIndex(where: { $0.id == activeID }) {
            blocks[idx].isRunning = false
            blocks[idx].exitCode = exitCode
            blocks[idx].finishedAt = Date()
        }
        activeBlockID = nil
        emulator.activeBlockBuffer = nil
        isCommandRunning = false
        // Refresh git branch in case the finished command was `git checkout` / `git switch` in-place.
        refreshGitBranchAsync(for: currentCwd)
        flushUINow()
    }

    /// コマンドの実行中にシェルが強制終了された場合は、結果が分かるように画面を残す。
    /// 次のコマンドを入力すると閉じる。
    private func handleShellExited(_ status: ShellExitStatus) {
        let interrupted = isCommandRunning
        if interrupted {
            if let activeID = activeBlockID, let idx = blocks.firstIndex(where: { $0.id == activeID }) {
                blocks[idx].shellExited = true
            }
            finishActiveBlock(exitCode: status.exitCode)
        }
        if case .exited = status {
            onRequestExit?()
        } else if interrupted {
            hasShellExited = true
            transport?.terminate()
            transport = nil
        } else {
            onRequestExit?()
        }
    }

    private func scheduleUIFlush() {
        guard pendingUIWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.flushUINow()
        }
        pendingUIWorkItem = work
        // Fullscreen TUI needs 120Hz responsiveness (8ms); block streaming coalesces at 32ms
        // so short commands like `la` finish in a single render on `finishActiveBlock`.
        let delay: TimeInterval = isFullscreenTerminalActive ? 0.008 : 0.032
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flushUINow() {
        pendingUIWorkItem?.cancel()
        pendingUIWorkItem = nil

        if needsBlockSync {
            needsBlockSync = false
            syncActiveBlockFromBuffer()
        }
        if needsScreenSync {
            needsScreenSync = false
            if isFullscreenTerminalActive {
                screenRevision &+= 1
            }
        }
    }

    private func syncActiveBlockFromBuffer(includePlainText: Bool = false) {
        guard let activeID = activeBlockID,
              let buffer = emulator.activeBlockBuffer,
              let idx = blocks.firstIndex(where: { $0.id == activeID }) else {
            return
        }
        let rendered = buffer.renderedLines()
        blocks[idx].renderedLines = rendered
        if includePlainText {
            blocks[idx].plainText = TerminalBlockBuffer.plainText(from: rendered)
        }
        blocks[idx].truncatedLineCount = buffer.truncatedLineCount
        blocks[idx].outputRevision &+= 1
    }

    private func cleanupTempDir() {
        launchSpec?.removeTemporaryFiles()
        launchSpec = nil
    }
}
