import Foundation
import MonitorCore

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
            if CommandRunner.run("/usr/bin/sudo", ["-n", "-l", path, "on"]).status == 0 {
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
        return CommandRunner.run("/usr/bin/sudo", ["-n", path, disabled ? "on" : "off"]).status == 0
    }
}
