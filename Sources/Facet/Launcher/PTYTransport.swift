import CTerminal
import Darwin
import Foundation

/// 子シェルの終了のしかた。`unknown` は終了状態を回収できなかった場合。
enum ShellExitStatus: Equatable, Sendable {
    case exited(Int)
    case signaled(Int)
    case unknown

    /// シェルと同じ表し方の終了コード。
    var exitCode: Int? {
        switch self {
        case .exited(let code): return code
        case .signaled(let signal): return 128 + signal
        case .unknown: return nil
        }
    }
}

/// PTY 上の子シェル1つ分の起動・入出力・回収を受け持つ、UI に依存しない層。
/// `onData` と `onExit` はメインスレッドで到着順に呼ばれる。
final class PTYTransport {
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

    private var holder: PTYFDHolder?
    private var backpressure: ReadBackpressure?
    private var source: DispatchSourceRead?
    private var childPID: pid_t = -1
    private let readQueue = DispatchQueue(label: "facet.terminal.pty.read", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "facet.terminal.pty.write", qos: .userInteractive)
    private let writeBudget = WriteBudget()

    init?(
        shellPath: String,
        argv: [String],
        environment: [String: String],
        directory: String,
        cols: Int,
        rows: Int,
        onData: @escaping @MainActor @Sendable (Data) -> Void,
        onExit: @escaping @MainActor @Sendable (ShellExitStatus) -> Void
    ) {
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var spawnedFD: Int32 = -1
        var spawnedPID: pid_t = -1
        let status = Self.withCStringArray(argv) { cArgv in
            Self.withCStringArray(envStrings) { cEnvp in
                shellPath.withCString { cShell in
                    directory.withCString { cCwd in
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
        guard status == 0, spawnedFD >= 0, spawnedPID > 0 else { return nil }

        let holder = PTYFDHolder(spawnedFD)
        self.holder = holder
        childPID = spawnedPID

        let source = DispatchSource.makeReadSource(fileDescriptor: spawnedFD, queue: readQueue)
        let backpressure = ReadBackpressure(source: source)
        self.backpressure = backpressure
        var readBuffer = [UInt8](repeating: 0, count: 16_384)
        source.setEventHandler {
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
                DispatchQueue.main.async {
                    defer { backpressure.recordConsumed(byteCount) }
                    MainActor.assumeIsolated { onData(combined) }
                }
            }

            if eof {
                backpressure.releaseBeforeCancel()
                source.cancel()
                let status = Self.reap(spawnedPID)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { onExit(status) }
                }
            }
        }
        source.setCancelHandler {
            holder.closeIfOpen()
        }
        self.source = source
        source.resume()
    }

    deinit {
        terminate()
    }

    func resize(cols: Int, rows: Int) {
        holder?.withFD { fd in
            if fd >= 0 {
                _ = facet_pty_set_winsize(fd, UInt16(cols), UInt16(rows))
            }
        }
    }

    func write(_ data: Data) {
        guard let holder, !data.isEmpty else { return }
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

    /// 何度呼んでも安全。FD は読み取りソースのキャンセルハンドラーだけが閉じる。
    func terminate() {
        backpressure?.releaseBeforeCancel()
        backpressure = nil
        if let source {
            self.source = nil
            holder = nil
            source.cancel()
        } else if let holder {
            self.holder = nil
            holder.closeIfOpen()
        }

        let pid = childPID
        childPID = -1
        if pid > 0, facet_pty_terminate_group(pid) == 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.18) {
                facet_pty_force_kill_group(pid)
            }
        }
    }

    /// EOF の直後はまだ終了処理中のことがあるため、少しだけ待つ。
    private static func reap(_ pid: pid_t) -> ShellExitStatus {
        for _ in 0..<50 {
            var raw: Int32 = 0
            switch facet_pty_reap(pid, &raw) {
            case 1:
                var code: Int32 = 0
                let signal = facet_pty_decode_status(raw, &code)
                return signal != 0 ? .signaled(Int(signal)) : .exited(Int(code))
            case 0:
                usleep(10_000)
            default:
                return .unknown
            }
        }
        return .unknown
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
