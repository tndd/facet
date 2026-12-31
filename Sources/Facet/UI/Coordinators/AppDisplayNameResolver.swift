import AppKit

/// Powerlog の Bundle ID を表示名とパスへ解決する。バックグラウンドキューから呼べる。
enum AppDisplayNameResolver {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: (name: String, path: String?)] = [:]

        func get(_ bundleID: String) -> (name: String, path: String?)? {
            lock.lock()
            defer { lock.unlock() }
            return cache[bundleID]
        }

        func set(_ bundleID: String, value: (name: String, path: String?)) {
            lock.lock()
            if cache.count >= 256 {
                cache.removeAll()
            }
            cache[bundleID] = value
            lock.unlock()
        }
    }

    private static let cache = Cache()

    static func resolve(forBundleID bundleID: String) -> (name: String, path: String?) {
        if let cached = cache.get(bundleID) {
            return cached
        }

        let resolved: (name: String, path: String?)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            // FileManager.displayName returns the localized Finder/macOS app name without leaking global CFBundle cache.
            let localized = FileManager.default.displayName(atPath: url.path)
            let strippedLocalized = localized.hasSuffix(".app")
                ? String(localized.dropLast(4))
                : localized
            let display: String
            if !strippedLocalized.isEmpty {
                display = strippedLocalized
            } else {
                let plistPath = url.appendingPathComponent("Contents/Info.plist").path
                let plist = FileManager.default.contents(atPath: plistPath)
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
                let cfDisplay = (plist?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let cfName = (plist?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                display = cfDisplay ?? cfName ?? url.deletingPathExtension().lastPathComponent
            }
            resolved = (display, url.path)
        } else {
            // Friendly fallback names for common macOS system services & daemons
            let knownServices: [(match: String, label: String)] = [
                ("Kotoeri", "日本語入力（ことえり）"),
                ("weather.widget", "天気ウィジェット"),
                ("com.openssh.sshd", "SSH (sshd)"),
                ("com.apple.WindowServer", "WindowServer"),
                ("com.apple.audio.coreaudiod", "オーディオ (coreaudiod)"),
                ("com.apple.kernel_task", "macOS カーネル"),
                ("com.apple.Spotlight", "Spotlight 検索"),
                ("com.apple.mdworker", "Spotlight 検索"),
                ("com.apple.corespotlightd", "Spotlight 検索"),
                ("com.apple.airportd", "Wi-Fi 通信"),
                ("DriverKit-AppleBCMWLAN", "Wi-Fi 通信"),
                ("XprotectFramework", "XProtect（セキュリティ）"),
                ("com.apple.mobileassetd", "システムデータ管理（mobileassetd）"),
                ("com.apple.softwareupdated", "ソフトウェアアップデート"),
                ("com.apple.backupd", "Time Machine"),
                ("com.apple.installd", "インストーラ"),
                ("com.apple.dasd", "システムスケジューラ"),
                ("com.apple.opendirectoryd", "OpenDirectory")
            ]
            if let match = knownServices.first(where: { bundleID.contains($0.match) }) {
                resolved = (match.label, nil)
            } else {
                let lastSegment = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
                resolved = (lastSegment, nil)
            }
        }

        cache.set(bundleID, value: resolved)
        return resolved
    }
}
