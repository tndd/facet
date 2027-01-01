import Foundation

let suites: [(String, () throws -> Void)] = [
    ("input", runInputAndConfigTests),
    ("power", runMonitorAndPowerTests),
    ("launcher", runLauncherAndNotesTests),
    ("terminal", runTerminalTests),
    ("sound", runSoundTests)
]
let selected = Set(CommandLine.arguments.dropFirst())
guard selected.isSubset(of: suites.map(\.0)) else {
    fputs("Usage: FacetTests [input power launcher terminal sound]\n", stderr)
    exit(2)
}
do {
    for (name, run) in suites where selected.isEmpty || selected.contains(name) {
        let start = ProcessInfo.processInfo.systemUptime
        try run()
        print("\(name): \(ProcessInfo.processInfo.systemUptime - start)s")
    }
} catch {
    fputs("UNCAUGHT TEST ERROR: \(error)\n", stderr)
    exit(1)
}

print("FacetTests finished: \(TestHarness.passed) passed, \(TestHarness.failed) failed")
exit(TestHarness.failed == 0 ? 0 : 1)
