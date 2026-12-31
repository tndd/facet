import Foundation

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
