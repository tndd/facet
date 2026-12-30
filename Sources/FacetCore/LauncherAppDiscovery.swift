import Foundation

public enum LauncherAppDiscovery {
    // Safari などは /Applications 側が非表示のリンクで、実体は Cryptex にある。
    public static let roots = [
        "/Applications",
        (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
        "/System/Applications",
        "/System/Cryptexes/App/System/Applications",
        "/System/Library/CoreServices/Applications"
    ]

    /// アップデートや削除でディレクトリだけ残ったバンドルを候補にしない。
    /// Avoids `Bundle(path:)` to prevent process-global CFBundle leaks and stale executable caches.
    public static func isLaunchable(_ path: String) -> Bool {
        let plistPath = (path as NSString).appendingPathComponent("Contents/Info.plist")
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let execName = plist["CFBundleExecutable"] as? String,
              !execName.isEmpty else {
            return false
        }
        let execPath = ((path as NSString).appendingPathComponent("Contents/MacOS") as NSString).appendingPathComponent(execName)
        return FileManager.default.isExecutableFile(atPath: execPath)
    }

    public static func watchDirectories(in roots: [String]) -> Set<String> {
        var paths = Set<String>()
        for root in roots {
            // Skip immutable Sealed System Volume roots so we don't hold idle kqueue FDs on /System/*.
            if root.hasPrefix("/System/") { continue }
            paths.insert(root)
            let children = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: root, isDirectory: true),
                includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            for child in children ?? [] where child.pathExtension.lowercased() != "app" {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    paths.insert(child.path)
                }
            }
        }
        return paths
    }

    public static func applications(in directories: [String] = roots) -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        var apps: [URL] = []

        func scan(_ directory: URL, includeSubfolders: Bool) {
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.localizedNameKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for url in children {
                if url.pathExtension.lowercased() == "app" {
                    let app = resolvedApplication(url)
                    guard seen.insert((app.path as NSString).standardizingPath).inserted, fm.fileExists(atPath: app.path) else { continue }
                    apps.append(app)
                } else if includeSubfolders, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    scan(url, includeSubfolders: false)
                }
            }
        }

        for path in directories {
            scan(URL(fileURLWithPath: path, isDirectory: true), includeSubfolders: true)
        }
        return apps
    }

    public static func resolvedApplication(_ url: URL) -> URL {
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { return url }
        return url.resolvingSymlinksInPath()
    }
}
