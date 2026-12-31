import AppKit

/// Facet と機能が重なり、同時に動かすと干渉する常駐アプリ。
enum ConflictingApps {
    static let menuDrawer = "MenuDrawer"

    private static let watched: [(bundleID: String, label: String)] = [
        ("local.codex.MenuDrawer", menuDrawer),
        ("com.hegenberg.BetterTouchTool", "BetterTouchTool"),
        ("com.lujjjh.LinearMouse", "LinearMouse")
    ]

    static func runningLabels() -> [String] {
        watched.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }.map(\.label)
    }

    static func terminateAll() {
        for entry in watched {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID) {
                app.terminate()
            }
        }
    }
}
