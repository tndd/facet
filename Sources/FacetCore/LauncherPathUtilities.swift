import Foundation

public enum LauncherPathUtilities {
    /// 索引更新前の削除・移動に対応するため、上位から表示枠が埋まるまで実在する候補を選ぶ。
    public static func visibleResults<S: Sequence>(
        _ ranked: S, limit: Int, path: (S.Element) -> String?
    ) -> [S.Element] {
        guard limit > 0 else { return [] }
        var result: [S.Element] = []
        for item in ranked {
            if let path = path(item), !isAvailable(path) { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }
    public static func isAvailable(_ path: String) -> Bool {
        !SpotlightQueryHelper.isExcludedSpotlightPath(path) && FileManager.default.fileExists(atPath: path)
    }

    public static func abbreviatePath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        if path == homeDirectory { return "~" }
        if path.hasPrefix(homeDirectory + "/") {
            return "~" + path.dropFirst(homeDirectory.count)
        }
        return path
    }
}
