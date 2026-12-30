import AppKit
import AntiSleepCore
import IOKit.pwr_mgt
import Darwin

struct CommandResult {
    let status: Int32
    let output: String
}

enum ShellCommand {
    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }
        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 8) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        let finished = DispatchSemaphore(value: 0)
        let readDone = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return CommandResult(status: -1, output: "") }
        // Close parent's copy of write end so EOF arrives immediately when the child exits.
        try? pipe.fileHandleForWriting.close()

        // Drain pipe concurrently using POSIX read() so outputs >64KB never deadlock the child
        // and cancellation/EOF never triggers an uncaught NSFileHandleOperationException.
        let readHandle = pipe.fileHandleForReading
        let readFD = readHandle.fileDescriptor
        let box = DataBox()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? readHandle.close()
                readDone.signal()
            }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(readFD, &buffer, buffer.count)
                if n > 0 {
                    collected.append(contentsOf: buffer[0..<n])
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            box.set(collected)
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            _ = readDone.wait(timeout: .now() + 1.0)
            return CommandResult(status: -2, output: "")
        }
        if readDone.wait(timeout: .now() + 2) == .timedOut {
            return CommandResult(status: -2, output: "")
        }
        return CommandResult(status: process.terminationStatus, output: String(decoding: box.get(), as: UTF8.self))
    }
}

enum PowerHelper {
    static let ownPath = "/Library/PrivilegedHelperTools/anti-sleep-pmset"
    static let legacyPath = "/Library/PrivilegedHelperTools/capsomnia-pmset"
    private static let probeLock = NSLock()
    private static var cachedPath: String?
    private static var lastCheckedUptime: TimeInterval = -.infinity
    private static let cacheTTL: TimeInterval = 60.0

    static func isTrusted(_ path: String) -> Bool {
        guard [ownPath, legacyPath].contains(path),
              let a = try? FileManager.default.attributesOfItem(atPath: path),
              (a[.type] as? FileAttributeType) == .typeRegular,
              (a[.ownerAccountID] as? NSNumber)?.uint32Value == 0,
              let permissions = (a[.posixPermissions] as? NSNumber)?.uint16Value else { return false }
        return permissions & 0o022 == 0 && FileManager.default.isExecutableFile(atPath: path)
    }

    static func availablePath(force: Bool = false) -> String? {
        probeLock.lock()
        defer { probeLock.unlock() }

        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastCheckedUptime) < cacheTTL {
            return cachedPath
        }

        var found: String?
        for path in [ownPath, legacyPath] where isTrusted(path) {
            if ShellCommand.run("/usr/bin/sudo", ["-n", "-l", path, "on"]).status == 0 {
                found = path
                break
            }
        }

        cachedPath = found
        lastCheckedUptime = ProcessInfo.processInfo.systemUptime
        return found
    }

    static func run(_ path: String, disabled: Bool) -> Bool {
        guard isTrusted(path) else { return false }
        return ShellCommand.run("/usr/bin/sudo", ["-n", path, disabled ? "on" : "off"]).status == 0
    }
}

/// Crash-safe recovery monitor subprocess: restores `SleepDisabled` if parent crashes unexpectedly.
enum RecoveryMonitor {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--restore-on-exit" else { return false }
        guard PowerHelper.isTrusted(args[2]), ["0", "1"].contains(args[3]) else { exit(64) }
        for number in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { signal(number, SIG_IGN) }
        try? FileHandle.standardOutput.write(contentsOf: Data("ready\n".utf8))
        let original = args[3] == "1"
        while let request = readLine() {
            if request == "handled" {
                // Parent explicitly confirmed clean teardown; never override external SleepDisabled state.
                exit(0)
            }
            guard request == "on" || request == "off" else { break }
            let disabled = request == "on"
            _ = PowerHelper.run(args[2], disabled: disabled)
            let reply = SystemPower.sleepDisabled() == disabled ? "1" : "0"
            try? FileHandle.standardOutput.write(contentsOf: Data(reply.utf8))
        }
        // Bounded fallback retry so a removed/broken helper never leaves an immortal orphan process.
        for _ in 0..<12 {
            if SystemPower.sleepDisabled() == original { exit(0) }
            _ = PowerHelper.run(args[2], disabled: original)
            if SystemPower.sleepDisabled() == original { exit(0) }
            Thread.sleep(forTimeInterval: 5)
        }
        exit(1)
    }
}

final class SystemPower: PowerBackend {
    private var assertion = IOPMAssertionID(0)
    private var recovery: Process?
    private var recoveryInput: Pipe?
    private var recoveryOutput: Pipe?
    private var recoveryExitSemaphore: DispatchSemaphore?

    deinit {
        _ = releaseIdleAssertion()
    }

    func acquireIdleAssertion() -> Bool {
        if assertion != 0,
           let properties = IOPMAssertionCopyProperties(assertion)?.takeRetainedValue() as? [String: Any],
           let level = properties[kIOPMAssertionLevelKey] as? NSNumber,
           level.intValue == kIOPMAssertionLevelOn { return true }
        guard releaseIdleAssertion() else { return false }
        return IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Facet: Anti-Sleep protection" as CFString, &assertion
        ) == kIOReturnSuccess
    }

    func releaseIdleAssertion() -> Bool {
        guard assertion != 0 else { return true }
        let result = IOPMAssertionRelease(assertion)
        guard result == kIOReturnSuccess || result == kIOReturnNotFound else { return false }
        assertion = 0
        return true
    }

    func conflictingAppIsRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.github.fuji-mak.capsomnia").isEmpty
    }

    func readSleepDisabled() -> Bool? { Self.sleepDisabled() }

    static func readRootDomainBool(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }

    static func sleepDisabled() -> Bool? {
        if let direct = readRootDomainBool("SleepDisabled") {
            return direct
        }
        let r = ShellCommand.run("/usr/bin/pmset", ["-g"])
        return r.status == 0 ? SleepSettingParser.parse(r.output) : nil
    }

    private static func pollReadable(fd: Int32, timeoutMs: Int32) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(max(0, timeoutMs)) / 1000.0
        while true {
            let remainingDouble = max(0.0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000.0).rounded()
            let remaining = Int32(min(Double(Int32.max), remainingDouble))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&descriptor, 1, remaining)
            if r > 0 {
                return (descriptor.revents & Int16(POLLIN)) != 0
            }
            if r < 0 && errno == EINTR {
                if ProcessInfo.processInfo.systemUptime >= deadline { return false }
                continue
            }
            return false
        }
    }

    private static func readExact(fd: Int32, count: Int, timeoutMs: Int32) -> Data? {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(max(0, timeoutMs)) / 1000.0
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let remainingDouble = max(0.0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000.0).rounded()
            let remaining = Int32(min(Double(Int32.max), remainingDouble))
            guard pollReadable(fd: fd, timeoutMs: remaining) else { return nil }
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), count - offset)
            }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return Data(buffer)
    }

    func armRecovery(restoring original: Bool) -> Bool {
        if let recovery, recovery.isRunning, recoveryInput != nil, recoveryOutput != nil { return true }
        guard let path = PowerHelper.availablePath() else { return false }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let exitSem = DispatchSemaphore(value: 0)
        let writeFD = input.fileHandleForWriting.fileDescriptor
        let readFD = output.fileHandleForReading.fileDescriptor
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--restore-on-exit", path, original ? "1" : "0"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in exitSem.signal() }
        do { try process.run() } catch { return false }
        // Close child-side pipe ends in parent so EOF/POLLHUP propagates cleanly if child exits.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        let answer = Self.readExact(fd: readFD, count: 6, timeoutMs: 5_000)
        guard answer == Data("ready\n".utf8), process.isRunning else {
            try? input.fileHandleForWriting.write(contentsOf: Data("handled\n".utf8))
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if exitSem.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            return false
        }
        recovery = process
        recoveryInput = input
        recoveryOutput = output
        recoveryExitSemaphore = exitSem
        return true
    }

    func disarmRecovery() -> Bool {
        let proc = recovery
        let input = recoveryInput
        let output = recoveryOutput
        let exitSem = recoveryExitSemaphore

        // Always clear stored handles so armRecovery() can never reuse a closed pipe.
        recovery = nil
        recoveryInput = nil
        recoveryOutput = nil
        recoveryExitSemaphore = nil

        try? input?.fileHandleForWriting.write(contentsOf: Data("handled\n".utf8))
        try? input?.fileHandleForWriting.close()
        try? output?.fileHandleForReading.close()

        guard let proc else { return true }
        if proc.isRunning, let exitSem {
            _ = exitSem.wait(timeout: .now() + 3)
        }
        return !proc.isRunning
    }

    /// Closes the recovery pipe WITHOUT sending `"handled\n"`, so the child exits its read loop
    /// and runs its fallback restoration loop to restore `original` SleepDisabled state.
    private func dropRecoveryPipeForFallback() {
        let input = recoveryInput
        let output = recoveryOutput
        recovery = nil
        recoveryInput = nil
        recoveryOutput = nil
        recoveryExitSemaphore = nil
        try? input?.fileHandleForWriting.close()
        try? output?.fileHandleForReading.close()
    }

    func setSleepDisabled(_ disabled: Bool) -> Bool {
        guard let recovery, recovery.isRunning, let recoveryInput, let recoveryOutput else { return false }
        do {
            try recoveryInput.fileHandleForWriting.write(contentsOf: Data((disabled ? "on\n" : "off\n").utf8))
        } catch {
            dropRecoveryPipeForFallback()
            return false
        }
        let readFD = recoveryOutput.fileHandleForReading.fileDescriptor
        guard let answer = Self.readExact(fd: readFD, count: 1, timeoutMs: 20_000) else {
            // Avoid leaving a stale unread reply byte, while keeping the recovery fallback armed
            // instead of sending `"handled"` and cancelling restoration.
            dropRecoveryPipeForFallback()
            return false
        }
        return answer == Data("1".utf8)
    }

    func lidIsClosed() -> Bool? {
        Self.readRootDomainBool("AppleClamshellState")
    }

    func turnDisplaysOff() -> Bool {
        ShellCommand.run("/usr/bin/pmset", ["displaysleepnow"]).status == 0
    }
}

/// Event-driven clamshell (lid open/close) observer using `IOPMrootDomain` IORegistry notifications.
/// Eliminates high-frequency polling when Anti-Sleep protection is enabled.
@MainActor
final class ClamshellMonitor {
    private final class Registration {
        var notifyPort: IONotificationPortRef?
        var notification: io_object_t = 0

        func invalidate() {
            if notification != 0 {
                IOObjectRelease(notification)
                notification = 0
            }
            if let port = notifyPort {
                IONotificationPortDestroy(port)
                notifyPort = nil
            }
        }

        deinit {
            invalidate()
        }
    }

    private var registration: Registration?
    private var lastClosed: Bool?
    private var onChange: ((Bool) -> Void)?

    func start(onChange: @escaping (Bool) -> Void) {
        stop()
        self.onChange = onChange
        self.lastClosed = SystemPower.readRootDomainBool("AppleClamshellState")

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let reg = Registration()
        reg.notifyPort = port
        registration = reg
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceInterestCallback = { refcon, service, _, _ in
            guard let refcon else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<ClamshellMonitor>.fromOpaque(refcon).takeUnretainedValue()
                let closed = IORegistryEntryCreateCFProperty(
                    service,
                    "AppleClamshellState" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? Bool
                guard let closed, closed != monitor.lastClosed else { return }
                monitor.lastClosed = closed
                monitor.onChange?(closed)
            }
        }
        let kr = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, callback, refcon, &reg.notification)
        if kr != KERN_SUCCESS {
            stop()
        }
    }

    func stop() {
        registration?.invalidate()
        registration = nil
        onChange = nil
        lastClosed = nil
    }
}
