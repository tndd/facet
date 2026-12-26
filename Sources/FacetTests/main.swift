import Foundation

do {
    try runInputAndConfigTests()
    runMonitorAndPowerTests()
    try runLauncherAndNotesTests()
    try runTerminalTests()
} catch {
    fputs("UNCAUGHT TEST ERROR: \(error)\n", stderr)
    exit(1)
}

print("FacetTests finished: \(TestHarness.passed) passed, \(TestHarness.failed) failed")
exit(TestHarness.failed == 0 ? 0 : 1)
