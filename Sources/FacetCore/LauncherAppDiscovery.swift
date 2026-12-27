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
