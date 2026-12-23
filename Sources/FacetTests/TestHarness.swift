import Foundation

enum TestHarness {
    static var passed = 0
    static var failed = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: \(msg)\n", stderr)
        }
    }
}

func check(_ cond: Bool, _ msg: String) {
    TestHarness.check(cond, msg)
}
