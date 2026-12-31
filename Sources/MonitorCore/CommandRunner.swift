import Foundation

public struct CommandResult: Sendable, Equatable {
    /// 起動に失敗した場合の `status`
    public static let launchFailed: Int32 = -1
    /// 時間内に終了しなかった（または出力を読み切れなかった）場合の `status`
    public static let timedOut: Int32 = -2

    public let status: Int32
    public let output: String
}

/// 外部コマンドを起動し、出力を回収する唯一の実装。
///
/// 読み取りは POSIX `read()` で行い、FD を閉じるのは読み取りスレッドだけにする。
/// `FileHandle` を別スレッドから閉じると捕捉できない例外で落ちるため。
public enum CommandRunner {
    private final class ReadState: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var cancelled = false
        func finish(_ newData: Data) { lock.withLock { data = newData } }
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
        var output: Data { lock.withLock { data } }
    }

    public static func run(
        _ path: String,
        _ arguments: [String],
        timeout: TimeInterval = 8,
        mergeStderr: Bool = true
    ) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        let finished = DispatchSemaphore(value: 0)
        let readDone = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = mergeStderr ? pipe : FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return CommandResult(status: CommandResult.launchFailed, output: "") }
        // 親側の書き込み端を閉じ、子の終了と同時に EOF が届くようにする。
        try? pipe.fileHandleForWriting.close()

        // 64KB を超える出力で子が詰まらないよう、終了待ちと並行して読み出す。
        let readHandle = pipe.fileHandleForReading
        let readFD = readHandle.fileDescriptor
        let state = ReadState()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? readHandle.close()
                readDone.signal()
            }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            // 孫プロセスがパイプを握り続けても、打ち切り後はこのスレッドが残らないようにする。
            while !state.isCancelled {
                var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                if ready < 0 { break }
                let n = Darwin.read(readFD, &buffer, buffer.count)
                if n > 0 {
                    collected.append(contentsOf: buffer[0..<n])
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            state.finish(collected)
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            state.cancel()
            _ = readDone.wait(timeout: .now() + 1)
            return CommandResult(status: CommandResult.timedOut, output: "")
        }
        if readDone.wait(timeout: .now() + 2) == .timedOut {
            state.cancel()
            return CommandResult(status: CommandResult.timedOut, output: "")
        }
        return CommandResult(status: process.terminationStatus, output: String(decoding: state.output, as: UTF8.self))
    }
}
