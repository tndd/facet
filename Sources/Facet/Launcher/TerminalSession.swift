import AppKit
import CTerminal
import Darwin
import FacetCore
import Foundation

struct TerminalCompletionCandidate: Identifiable, Equatable {
    let id: String
    let label: String
    let replacement: String
    let isDirectory: Bool
    let isCommand: Bool
}

struct TerminalBlockModel: Identifiable, Equatable {
    let id: UUID
    let command: String
    let cwd: String
    let startedAt: Date
    var finishedAt: Date?
    var exitCode: Int?
    var isRunning: Bool
    var usedAlternateScreen: Bool
    var renderedLines: [[TerminalStyledSpan]]
    var plainText: String
    var truncatedLineCount: Int
    var outputRevision: UInt64 = 0
    var isCollapsed: Bool = false

    static func == (lhs: TerminalBlockModel, rhs: TerminalBlockModel) -> Bool {
        lhs.id == rhs.id
            && lhs.command == rhs.command
            && lhs.cwd == rhs.cwd
            && lhs.startedAt == rhs.startedAt
            && lhs.finishedAt == rhs.finishedAt
            && lhs.exitCode == rhs.exitCode
            && lhs.isRunning == rhs.isRunning
            && lhs.usedAlternateScreen == rhs.usedAlternateScreen
            && lhs.truncatedLineCount == rhs.truncatedLineCount
            && lhs.outputRevision == rhs.outputRevision
            && lhs.isCollapsed == rhs.isCollapsed
    }

    var durationText: String? {
        guard let finishedAt else { return nil }
        let elapsed = max(0, finishedAt.timeIntervalSince(startedAt))
        if elapsed < 0.01 { return nil }
        if elapsed < 1.0 {
            return String(format: "%.0fms", elapsed * 1000)
        }
        if elapsed < 60.0 {
            return String(format: "%.1fs", elapsed)
        }
        let mins = Int(elapsed) / 60
        let secs = Int(elapsed) % 60
        return "\(mins)m\(secs)s"
    }
}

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

    /// Shared thread-safe holder for the active PTY master file descriptor using a reader-writer lock:
    /// read(), write()/poll(), and ioctl(TIOCSWINSZ) run concurrently under shared read locks,
    /// while closeIfOpen() takes an exclusive write lock so the FD is never closed/recycled mid-use.
    private final class PTYFDHolder: @unchecked Sendable {
        private var rwlock = pthread_rwlock_t()
        private var fd: Int32

        init(_ fd: Int32) {
            self.fd = fd
            pthread_rwlock_init(&rwlock, nil)
        }

        deinit {
            closeIfOpen()
            pthread_rwlock_destroy(&rwlock)
        }

        func withFD<R>(_ body: (Int32) -> R) -> R {
            pthread_rwlock_rdlock(&rwlock)
            defer { pthread_rwlock_unlock(&rwlock) }
            return body(fd)
        }

        func closeIfOpen() {
            pthread_rwlock_wrlock(&rwlock)
            let current = fd
            fd = -1
            pthread_rwlock_unlock(&rwlock)
            if current >= 0 {
                Darwin.close(current)
            }
        }
    }

    /// Backpressure gate between readQueue and @MainActor so fast PTY producers (`yes`, `cat huge.log`)
    /// pause kernel reads instead of flooding MainActor memory and freezing UI input.
    /// All suspend()/resume() calls are serialized inside `lock` to prevent libdispatch over-resume crashes.
    private final class ReadBackpressure: @unchecked Sendable {
        private let lock = NSLock()
        private let highWaterBytes = 512 * 1024
        private let lowWaterBytes = 128 * 1024
        private var pendingBytes = 0
        private var suspended = false
        private var cancelled = false
        private weak var source: DispatchSourceRead?

        init(source: DispatchSourceRead) {
            self.source = source
        }

        func recordEnqueued(_ bytes: Int) {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled, let src = source else { return }
            pendingBytes += bytes
            if !suspended && pendingBytes >= highWaterBytes {
                suspended = true
                src.suspend()
            }
        }

        func recordConsumed(_ bytes: Int) {
            lock.lock()
            defer { lock.unlock() }
            pendingBytes = max(0, pendingBytes - bytes)
            guard !cancelled, suspended, pendingBytes <= lowWaterBytes, let src = source else { return }
            suspended = false
            src.resume()
        }

        func releaseBeforeCancel() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            let wasSuspended = suspended
            suspended = false
            pendingBytes = 0
            let src = source
            source = nil
            // libdispatch requires a suspended source to be resumed before final deallocation.
            if wasSuspended {
                src?.resume()
            }
        }
    }

    private final class WriteBudget: @unchecked Sendable {
        private let lock = NSLock()
        private var queuedBytes = 0
        private let maxBytes = 2 * 1024 * 1024

        func tryReserve(_ bytes: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard queuedBytes + bytes <= maxBytes else { return false }
            queuedBytes += bytes
            return true
        }

        func release(_ bytes: Int) {
            lock.lock()
            queuedBytes = max(0, queuedBytes - bytes)
            lock.unlock()
        }
    }

    private final class PathExecutablesCache: @unchecked Sendable {
        static let shared = PathExecutablesCache()
        private static let ttlSeconds: TimeInterval = 60.0
        private let lock = NSLock()
        private var entries: [String: (fetchedAt: TimeInterval, executables: Set<String>)] = [:]

        func get(_ pathEnv: String) -> Set<String>? {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[pathEnv], (now - entry.fetchedAt) <= Self.ttlSeconds else {
                entries.removeValue(forKey: pathEnv)
                return nil
            }
            return entry.executables
        }

        func set(_ pathEnv: String, executables: Set<String>) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            if entries.count >= 8 {
                entries.removeAll()
            }
            entries[pathEnv] = (now, executables)
            lock.unlock()
        }
    }

    private var fdHolder: PTYFDHolder?
    private var readBackpressure: ReadBackpressure?
    private var childPID: pid_t = -1
    private var readSource: DispatchSourceRead?
    private let readQueue = DispatchQueue(label: "facet.terminal.pty.read", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "facet.terminal.pty.write", qos: .userInteractive)
    private let writeBudget = WriteBudget()
    private var tempConfigDir: URL?
    private var pendingCommand: String?
    private var activeBlockID: UUID?
    private var hasReceivedInitialReady = false
    private var sessionGeneration: UInt64 = 0

    private var pendingUIWorkItem: DispatchWorkItem?
    private var pendingCommandScanWorkItem: DispatchWorkItem?
    private var needsBlockSync = false
    private var needsScreenSync = false
    private var cachedCommandNames: [String] = TerminalSession.shellBuiltins
    private var shellPathEnv: String = ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private var shellAliases: [String] = []
    private var commandScanGeneration: UInt64 = 0
    private var gitBranchGeneration: UInt64 = 0

    private static let shellBuiltins: [String] = [
        "alias", "bg", "cd", "clear", "echo", "eval", "exec", "exit", "export",
        "false", "fg", "history", "jobs", "kill", "open", "pwd", "set", "setopt",
        "source", "true", "type", "unalias", "unset", "unsetopt", "which"
    ]

    init() {
        emulator.onEvent = { [weak self] event in
            self?.handleEmulatorEvent(event)
        }
    }

    deinit {
        let holder = fdHolder
        let bp = readBackpressure
        let source = readSource
        let pid = childPID
        let dir = tempConfigDir
        pendingCommandScanWorkItem?.cancel()
        bp?.releaseBeforeCancel()
        if let source {
            // Cancel handler owns closing holder; never double-close FD directly here.
            source.cancel()
        } else {
            holder?.closeIfOpen()
        }
        if pid > 0 {
            let reaped = facet_pty_terminate_group(pid)
            if reaped == 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                    facet_pty_force_kill_group(pid)
                }
            }
        }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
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
        shellAliases = []
        scheduleCommandNamesRefresh(delay: 0.12)

        let shellPath = Self.resolveShellPath()
        let isZsh = shellPath.hasSuffix("/zsh") || shellPath == "zsh"
        let isBash = shellPath.hasSuffix("/bash") || shellPath == "bash"

        let launchSpec: (argv: [String], extraEnv: [String: String], tempDir: URL?)
        if isZsh, let zdotDir = Self.createZshIntegrationDirectory() {
            launchSpec = (
                argv: [shellPath, "-l", "-i"],
                extraEnv: [
                    "ZDOTDIR": zdotDir.path,
                    "FACET_ORIG_ZDOTDIR": ProcessInfo.processInfo.environment["ZDOTDIR"] ?? NSHomeDirectory(),
                    "POWERLEVEL9K_INSTANT_PROMPT": "off"
                ],
                tempDir: zdotDir
            )
        } else if isBash, let rcDir = Self.createBashIntegrationDirectory() {
            let rcFile = rcDir.appendingPathComponent("facet.bashrc").path
            launchSpec = (
                argv: [shellPath, "--rcfile", rcFile, "-i"],
                extraEnv: [:],
                tempDir: rcDir
            )
        } else {
            launchSpec = (argv: [shellPath, "-i"], extraEnv: [:], tempDir: nil)
        }

        tempConfigDir = launchSpec.tempDir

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
        for (k, v) in launchSpec.extraEnv {
            env[k] = v
        }

        let envStrings = env.map { "\($0.key)=\($0.value)" }

        var spawnedFD: Int32 = -1
        var spawnedPID: pid_t = -1
        let status = Self.withCStringArray(launchSpec.argv) { cArgv in
            Self.withCStringArray(envStrings) { cEnvp in
                shellPath.withCString { cShell in
                    startDir.withCString { cCwd in
                        facet_pty_spawn(
                            cShell,
                            cArgv,
                            cEnvp,
                            cCwd,
                            UInt16(max(10, min(500, cols))),
                            UInt16(max(4, min(200, rows))),
                            &spawnedFD,
                            &spawnedPID
                        )
                    }
                }
            }
        }

        guard status == 0, spawnedFD >= 0, spawnedPID > 0 else {
            lastError = "シェルの起動に失敗しました"
            cleanupTempDir()
            return
        }

        let holder = PTYFDHolder(spawnedFD)
        fdHolder = holder
        childPID = spawnedPID

        let source = DispatchSource.makeReadSource(fileDescriptor: spawnedFD, queue: readQueue)
        let backpressure = ReadBackpressure(source: source)
        readBackpressure = backpressure
        var readBuffer = [UInt8](repeating: 0, count: 16_384)
        source.setEventHandler { [weak self] in
            var chunks: [Data] = []
            var eof = false

            holder.withFD { fd in
                guard fd >= 0 else {
                    eof = true
                    return
                }
                while true {
                    let n = Darwin.read(fd, &readBuffer, readBuffer.count)
                    if n > 0 {
                        chunks.append(Data(readBuffer[0..<n]))
                        if chunks.count >= 16 { break }
                    } else if n == 0 {
                        eof = true
                        break
                    } else {
                        if errno == EAGAIN || errno == EINTR {
                            break
                        }
                        eof = true
                        break
                    }
                }
            }

            if !chunks.isEmpty {
                let combined: Data
                if chunks.count == 1 {
                    combined = chunks[0]
                } else {
                    var merged = Data()
                    merged.reserveCapacity(chunks.reduce(0) { $0 + $1.count })
                    for c in chunks { merged.append(c) }
                    combined = merged
                }
                let byteCount = combined.count
                backpressure.recordEnqueued(byteCount)
                // Use DispatchQueue.main.async for strict FIFO ordering across chunks and EOF.
                DispatchQueue.main.async { [weak self] in
                    defer { backpressure.recordConsumed(byteCount) }
                    MainActor.assumeIsolated {
                        guard let self, self.sessionGeneration == gen else { return }
                        self.consumePTYData(combined)
                    }
                }
            }

            if eof {
                backpressure.releaseBeforeCancel()
                source.cancel()
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.sessionGeneration == gen else { return }
                        self.handleShellExited()
                    }
                }
            }
        }
        source.setCancelHandler {
            holder.closeIfOpen()
        }
        readSource = source
        source.resume()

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

        readBackpressure?.releaseBeforeCancel()
        readBackpressure = nil
        if let source = readSource {
            readSource = nil
            fdHolder = nil
            source.cancel()
        } else if let holder = fdHolder {
            fdHolder = nil
            holder.closeIfOpen()
        }

        let pid = childPID
        childPID = -1
        if pid > 0 {
            let reaped = facet_pty_terminate_group(pid)
            if reaped == 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.18) {
                    facet_pty_force_kill_group(pid)
                }
            }
        }

        cleanupTempDir()

        blocks.removeAll()
        commandHistory.removeAll()
        emulator.activeBlockBuffer = nil
        emulator.reset()
        activeBlockID = nil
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
        fdHolder?.withFD { fd in
            if fd >= 0 {
                _ = facet_pty_set_winsize(fd, UInt16(clampedCols), UInt16(clampedRows))
            }
        }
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
        if trimmed == "exit" || trimmed == "logout" {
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
        guard fdHolder != nil, !text.isEmpty else { return }
        writeDataToPTY(Data(text.utf8))
    }

    func sendPaste(_ text: String) {
        guard !text.isEmpty else { return }
        if emulator.bracketedPasteMode {
            sendRawInput("\u{1B}[200~" + text + "\u{1B}[201~")
        } else {
            sendRawInput(text)
        }
    }

    func sendControl(_ byte: UInt8) {
        guard fdHolder != nil else { return }
        writeDataToPTY(Data([byte]))
    }

    func interrupt() {
        sendControl(0x03) // Ctrl+C (SIGINT)
    }

    /// Tab completion for commands (first token from login shell `$PATH` + aliases + builtins)
    /// and shell-escaped file/folder paths relative to `currentCwd`.
    func completions(for input: String) -> (tokenStart: String.Index, commonInput: String?, candidates: [TerminalCompletionCandidate]) {
        let (tokenStart, isCommandPosition) = TerminalCompletionHelper.parseActiveToken(in: input)
        let rawToken = String(input[tokenStart...])
        let token = TerminalCompletionHelper.unescapeShellPath(rawToken)
        let basePrefix = String(input[..<tokenStart])

        // Command completion (first word, non-path token)
        if isCommandPosition && !token.isEmpty && !token.contains("/") && !token.hasPrefix(".") && !token.hasPrefix("~") {
            let names = cachedCommandNames
            let matches = names.filter { $0.hasPrefix(token) }
            guard let first = matches.first else {
                return (tokenStart, nil, [])
            }

            var common = first
            for candidate in matches.dropFirst() {
                common = commonPrefix(common, candidate)
                if common.isEmpty { break }
            }

            let limited = matches.prefix(40).map { name in
                TerminalCompletionCandidate(
                    id: "cmd:\(name)",
                    label: name,
                    replacement: basePrefix + name,
                    isDirectory: false,
                    isCommand: true
                )
            }
            let commonInput: String?
            if matches.count == 1 {
                commonInput = basePrefix + first
            } else if common.count > token.count {
                commonInput = basePrefix + common
            } else {
                commonInput = nil
            }
            return (tokenStart, commonInput, Array(limited))
        }

        // Path completion (supports empty token after space, ~, ~/..., absolute /..., relative paths, and escaped spaces)
        let expandedToken: String
        let tokenDisplayPrefix: String
        if token == "~" {
            return (
                tokenStart,
                basePrefix + "~/",
                [TerminalCompletionCandidate(id: "path:~/", label: "~/", replacement: basePrefix + "~/", isDirectory: true, isCommand: false)]
            )
        } else if token.hasPrefix("~/") {
            expandedToken = NSHomeDirectory() + String(token.dropFirst(1))
            let nsTok = token as NSString
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else {
                let dir = nsTok.deletingLastPathComponent
                tokenDisplayPrefix = dir.hasSuffix("/") ? dir : (dir + "/")
            }
        } else if token.hasPrefix("/") {
            expandedToken = token
            let nsTok = token as NSString
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else {
                let dir = nsTok.deletingLastPathComponent
                tokenDisplayPrefix = dir.hasSuffix("/") ? dir : (dir + "/")
            }
        } else if token.isEmpty {
            expandedToken = currentCwd + "/"
            tokenDisplayPrefix = ""
        } else {
            expandedToken = (currentCwd as NSString).appendingPathComponent(token)
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else if let slash = token.lastIndex(of: "/") {
                tokenDisplayPrefix = String(token[...slash])
            } else {
                tokenDisplayPrefix = ""
            }
        }

        let nsExpanded = expandedToken as NSString
        let searchDir: String
        let prefix: String
        if token.isEmpty || token.hasSuffix("/") {
            searchDir = expandedToken
            prefix = ""
        } else {
            searchDir = nsExpanded.deletingLastPathComponent
            prefix = nsExpanded.lastPathComponent
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: searchDir) else {
            return (tokenStart, nil, [])
        }

        let showHidden = prefix.hasPrefix(".")
        let matches = entries.filter { name in
            if !showHidden && name.hasPrefix(".") { return false }
            return prefix.isEmpty || name.hasPrefix(prefix)
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        guard let first = matches.first else {
            return (tokenStart, nil, [])
        }

        var common = first
        for candidate in matches.dropFirst() {
            common = commonPrefix(common, candidate)
            if common.isEmpty { break }
        }

        let escapedDisplayPrefix = TerminalCompletionHelper.escapeShellPath(tokenDisplayPrefix)
        let fm = FileManager.default
        let candidates: [TerminalCompletionCandidate] = matches.prefix(40).map { name in
            let fullMatchPath = (searchDir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            let dirFlag = fm.fileExists(atPath: fullMatchPath, isDirectory: &isDir) && isDir.boolValue
            let label = dirFlag ? name + "/" : name
            let escapedName = TerminalCompletionHelper.escapeShellPath(name) + (dirFlag ? "/" : "")
            let replacement = basePrefix + escapedDisplayPrefix + escapedName
            return TerminalCompletionCandidate(
                id: "path:\(fullMatchPath)",
                label: label,
                replacement: replacement,
                isDirectory: dirFlag,
                isCommand: false
            )
        }

        let commonInput: String?
        if matches.count == 1, let only = candidates.first {
            commonInput = only.replacement
        } else if common.count > prefix.count {
            commonInput = basePrefix + escapedDisplayPrefix + TerminalCompletionHelper.escapeShellPath(common)
        } else {
            commonInput = nil
        }

        return (tokenStart, commonInput, candidates)
    }

    private func scheduleCommandNamesRefresh(delay: TimeInterval = 0.06) {
        pendingCommandScanWorkItem?.cancel()
        commandScanGeneration &+= 1
        let gen = commandScanGeneration
        let pathEnv = shellPathEnv
        let aliases = shellAliases
        let builtins = Self.shellBuiltins

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let pathBins: Set<String>
                if let cachedPathBins = PathExecutablesCache.shared.get(pathEnv) {
                    pathBins = cachedPathBins
                } else {
                    var found = Set<String>()
                    let fm = FileManager.default
                    var visitedDirs = Set<String>()
                    for rawDir in pathEnv.split(separator: ":") {
                        let dir = String(rawDir)
                        guard !dir.isEmpty, visitedDirs.insert(dir).inserted else { continue }
                        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                        for name in items where !name.hasPrefix(".") {
                            if found.contains(name) { continue }
                            let fullPath = (dir as NSString).appendingPathComponent(name)
                            if fm.isExecutableFile(atPath: fullPath) {
                                found.insert(name)
                            }
                        }
                    }
                    PathExecutablesCache.shared.set(pathEnv, executables: found)
                    pathBins = found
                }

                var seen = pathBins
                for b in builtins { seen.insert(b) }
                for aliasName in aliases where !aliasName.isEmpty { seen.insert(aliasName) }
                let sorted = seen.sorted()
                Task { @MainActor [weak self] in
                    guard let self, self.commandScanGeneration == gen else { return }
                    self.cachedCommandNames = sorted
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
            let branch = Self.detectGitBranch(in: directory)
            Task { @MainActor [weak self] in
                guard let self, self.gitBranchGeneration == gen, self.currentCwd == directory else { return }
                if self.currentGitBranch != branch {
                    self.currentGitBranch = branch
                }
            }
        }
    }

    // MARK: - Private PTY I/O & Event Dispatch

    private func writeDataToPTY(_ data: Data) {
        guard let holder = fdHolder, !data.isEmpty else { return }
        let byteCount = data.count
        let budget = writeBudget
        guard budget.tryReserve(byteCount) else { return }

        writeQueue.async {
            defer { budget.release(byteCount) }
            // Write asynchronously off @MainActor using poll(POLLOUT) with a bounded deadline
            // so stalled/non-reading child processes can never deadlock the main thread.
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                let deadline = ProcessInfo.processInfo.systemUptime + 2.0
                while offset < data.count {
                    let step = holder.withFD { fd -> (written: Int, err: Int32, closed: Bool) in
                        guard fd >= 0 else { return (0, 0, true) }
                        let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                        return (n, errno, false)
                    }
                    if step.closed { break }
                    if step.written > 0 {
                        offset += step.written
                        continue
                    }
                    if step.err == EINTR { continue }
                    if step.err == EAGAIN || step.err == EWOULDBLOCK {
                        let remainingDouble = max(0.0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000.0).rounded()
                        let remainingMs = Int32(min(Double(Int32.max), remainingDouble))
                        guard remainingMs > 0 else { break }
                        // Shared rdlock allows readQueue & resize() to run concurrently; cap slice to 20ms
                        // so closeIfOpen()'s exclusive wrlock never stalls.
                        let ready = holder.withFD { fd -> Bool in
                            guard fd >= 0 else { return false }
                            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                            let r = poll(&pfd, 1, min(remainingMs, 20))
                            return r > 0 && (pfd.revents & Int16(POLLOUT)) != 0
                        }
                        if !ready && ProcessInfo.processInfo.systemUptime >= deadline { break }
                        continue
                    }
                    break
                }
            }
        }
    }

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

    private func finishActiveBlock(exitCode: Int) {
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

    private func handleShellExited() {
        if isCommandRunning {
            finishActiveBlock(exitCode: 0)
        }
        onRequestExit?()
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
        if let dir = tempConfigDir {
            try? FileManager.default.removeItem(at: dir)
            tempConfigDir = nil
        }
    }

    // MARK: - Shell Integration Bootstrap & Helpers

    private static func resolveShellPath() -> String {
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if FileManager.default.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/bash"
    }

    private static func createZshIntegrationDirectory() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("facet-zdotdir-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let zshenv = """
            if [[ -f "${FACET_ORIG_ZDOTDIR:-$HOME}/.zshenv" ]]; then
                source "${FACET_ORIG_ZDOTDIR:-$HOME}/.zshenv"
            fi
            """
            let zprofile = """
            if [[ -f "${FACET_ORIG_ZDOTDIR:-$HOME}/.zprofile" ]]; then
                source "${FACET_ORIG_ZDOTDIR:-$HOME}/.zprofile"
            fi
            """
            let zshrc = """
            export ZDOTDIR="${FACET_ORIG_ZDOTDIR:-$HOME}"
            if [[ -f "${ZDOTDIR}/.zshrc" ]]; then
                source "${ZDOTDIR}/.zshrc"
            fi
            unsetopt zle prompt_sp prompt_cr 2>/dev/null
            PROMPT=""
            RPROMPT=""
            PS1=""
            RPS1=""
            PROMPT2=""
            SPROMPT=""
            precmd_functions=()
            preexec_functions=()
            __facet_preexec() {
                stty echo 2>/dev/null
                printf '\\033]633;C\\007'
            }
            __facet_precmd() {
                local __facet_ec=$?
                stty -echo 2>/dev/null
                printf '\\033]633;D;%d\\007\\033]633;P;Cwd=%s\\007\\033]633;A\\007' "$__facet_ec" "$PWD"
            }
            preexec_functions=(__facet_preexec)
            precmd_functions=(__facet_precmd)
            printf '\\033]633;P;Path=%s\\007\\033]633;P;Aliases=%s\\007' "$PATH" "${(j:,:)${(k)aliases}}"
            """
            let zlogin = """
            if [[ -f "${FACET_ORIG_ZDOTDIR:-$HOME}/.zlogin" ]]; then
                source "${FACET_ORIG_ZDOTDIR:-$HOME}/.zlogin"
            fi
            """

            try zshenv.write(to: dir.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
            try zprofile.write(to: dir.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
            try zshrc.write(to: dir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try zlogin.write(to: dir.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)
            return dir
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private static func createBashIntegrationDirectory() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("facet-bashrc-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bashrc = """
            if [ -f /etc/profile ]; then source /etc/profile; fi
            if [ -f "$HOME/.bash_profile" ]; then source "$HOME/.bash_profile"; fi
            if [ -f "$HOME/.bashrc" ]; then source "$HOME/.bashrc"; fi
            PS1=""
            PS2=""
            __facet_running=0
            __facet_preexec() {
                if [ "$__facet_running" = "0" ] && [ "$BASH_COMMAND" != "__facet_precmd" ]; then
                    __facet_running=1
                    stty echo 2>/dev/null
                    printf '\\033]633;C\\007'
                fi
            }
            __facet_precmd() {
                local __facet_ec=$?
                __facet_running=0
                stty -echo 2>/dev/null
                printf '\\033]633;D;%d\\007\\033]633;P;Cwd=%s\\007\\033]633;A\\007' "$__facet_ec" "$PWD"
            }
            trap '__facet_preexec' DEBUG
            PROMPT_COMMAND="__facet_precmd"
            printf '\\033]633;P;Path=%s\\007\\033]633;P;Aliases=%s\\007' "$PATH" "$(compgen -a 2>/dev/null | paste -sd, -)"
            """
            try bashrc.write(to: dir.appendingPathComponent("facet.bashrc"), atomically: true, encoding: .utf8)
            return dir
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private nonisolated static func detectGitBranch(in directory: String) -> String? {
        var url = URL(fileURLWithPath: directory)
        let fm = FileManager.default
        for _ in 0..<12 {
            let dotGit = url.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                let headURL: URL
                if isDir.boolValue {
                    headURL = dotGit.appendingPathComponent("HEAD")
                } else if let pointer = try? String(contentsOf: dotGit, encoding: .utf8),
                          pointer.hasPrefix("gitdir:") {
                    let rawPath = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let gitDirURL = rawPath.hasPrefix("/")
                        ? URL(fileURLWithPath: rawPath)
                        : url.appendingPathComponent(rawPath)
                    headURL = gitDirURL.appendingPathComponent("HEAD")
                } else {
                    return nil
                }
                if let head = try? String(contentsOf: headURL, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines) {
                    if head.hasPrefix("ref: refs/heads/") {
                        return String(head.dropFirst("ref: refs/heads/".count))
                    }
                    return String(head.prefix(7))
                }
                return nil
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    private func commonPrefix(_ a: String, _ b: String) -> String {
        var result = ""
        for (ca, cb) in zip(a, b) {
            if ca == cb {
                result.append(ca)
            } else {
                break
            }
        }
        return result
    }

    private static func withCStringArray<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
        var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        ptrs.append(nil)
        defer {
            for p in ptrs where p != nil {
                free(p)
            }
        }
        return ptrs.withUnsafeBufferPointer { buf in
            body(buf.baseAddress!)
        }
    }
}
