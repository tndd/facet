import AppKit

// Must run before NSApplication starts so `--restore-on-exit` watchdog works cleanly.
if RecoveryMonitor.runIfRequested() {
    exit(0)
}

#if DEBUG
if CommandLine.arguments.contains("--regression-tests") {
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
