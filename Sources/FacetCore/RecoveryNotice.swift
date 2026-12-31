import Foundation

/// 読み込めずに退避した保存データのうち、利用者がまだ確認していないもの。
public struct RecoveryNotice: Equatable, Sendable {
    private static let acknowledgedKey = "facet.recovery.acknowledgedFiles"

    /// 初期値に戻した設定の項目。空文字列は設定全体を表す。
    public let configItems: [String]
    public let files: [URL]

    public static func pending(historyFiles: [URL], defaults: UserDefaults) -> RecoveryNotice? {
        let acknowledged = Set(defaults.stringArray(forKey: acknowledgedKey) ?? [])
        let files = historyFiles.flatMap(AtomicJSONStore.quarantinedFiles(of:))
            .filter { !acknowledged.contains($0.lastPathComponent) }
        let items = ConfigStore.recoveredItems(in: defaults)
        return items.isEmpty && files.isEmpty ? nil : RecoveryNotice(configItems: items, files: files)
    }

    /// 退避したファイルは残したまま、次から知らせないようにする。
    public func acknowledge(in defaults: UserDefaults) {
        if !files.isEmpty {
            let known = defaults.stringArray(forKey: Self.acknowledgedKey) ?? []
            defaults.set(known + files.map(\.lastPathComponent), forKey: Self.acknowledgedKey)
        }
        if !configItems.isEmpty { ConfigStore.acknowledgeRecovery(in: defaults) }
    }

    public var message: String {
        var lines: [String] = []
        if configItems.contains("") {
            lines.append("設定を読み込めなかったため、すべて初期値に戻しました。")
        } else if !configItems.isEmpty {
            lines.append("次の設定は読み込めなかったため、初期値に戻すか除外しました: \(configItems.joined(separator: "、"))")
        }
        if !configItems.isEmpty {
            lines.append("元の内容は環境設定の \(ConfigStore.corruptBackupKey) に残しています。")
        }
        for file in files {
            lines.append("\(Self.label(for: file))を読み込めなかったため、\(file.lastPathComponent) へ退避しました。")
        }
        return lines.joined(separator: "\n")
    }

    private static func label(for file: URL) -> String {
        let name = file.lastPathComponent
        if name.hasPrefix("clipboard") { return "クリップボード履歴" }
        if name.hasPrefix("frecency") { return "起動履歴" }
        if name.hasPrefix("battery") { return "バッテリー履歴" }
        return "保存データ"
    }
}
