import AppKit
import AntiSleepCore
import MonitorCore
import IOKit.pwr_mgt
import Darwin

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
        let r = CommandRunner.run("/usr/bin/pmset", ["-g"])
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
        CommandRunner.run("/usr/bin/pmset", ["displaysleepnow"]).status == 0
    }
}
