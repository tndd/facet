import AppKit

// Must run before NSApplication starts so `--restore-on-exit` watchdog works cleanly.
if RecoveryMonitor.runIfRequested() {
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
