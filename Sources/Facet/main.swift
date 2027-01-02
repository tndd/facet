import AppKit
import Darwin

// Ignore SIGPIPE process-wide so writing to a closed helper/PTY pipe returns EPIPE instead of killing the app.
signal(SIGPIPE, SIG_IGN)

// Must run before NSApplication starts so `--restore-on-exit` watchdog works cleanly.
if RecoveryMonitor.runIfRequested() {
    exit(0)
}

#if DEBUG
if CommandLine.arguments.contains("--check-trackpad") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let monitor = ForceTouchMonitor(config: .init()) { _ in }
        monitor.start()
        precondition(monitor.pressureSubscriptionsActive)
        monitor.pauseForSleep()
        precondition(!monitor.pressureSubscriptionsActive)
        monitor.resumeFromSleep()
        precondition(monitor.pressureSubscriptionsActive)
        print("筆圧監視の再開を確認。Quartz 経由: \(monitor.usesGestureTap) 接続台数: \(monitor.attachedDeviceCount)")
        monitor.stop()
    }
    exit(0)
}

if CommandLine.arguments.contains("--check-shelf-target") {
    MainActor.assumeIsolated { ShelfProbe.runTarget() }
}
if let index = CommandLine.arguments.firstIndex(of: "--check-shelf-real"), CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    MainActor.assumeIsolated { ShelfProbe.runReal(folder: folder) }
}
if let index = CommandLine.arguments.firstIndex(of: "--check-shelf-ui"), CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    MainActor.assumeIsolated { ShelfProbe.runUI(folder: folder) }
}
if let index = CommandLine.arguments.firstIndex(of: "--check-shelf"), CommandLine.arguments.count > index + 1 {
    let output = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    MainActor.assumeIsolated { ShelfProbe.run(
        output: output,
        resuming: CommandLine.arguments.firstIndex(of: "--resume").flatMap { pid_t(CommandLine.arguments[$0 + 1]) },
        leaving: CommandLine.arguments.contains("--leave")
    ) }
}

if CommandLine.arguments.dropFirst().first == "--regression-tests" {
    try MainActor.assumeIsolated { try runRegressionTests() }
    exit(0)
}
#endif

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
