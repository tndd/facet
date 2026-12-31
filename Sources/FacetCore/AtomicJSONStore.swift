import Foundation

public enum AtomicJSONStore {
    public static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// 解釈できないファイルを別名へ退避する。原本を残したまま新規の保存を再開できる。
    public static func quarantine(_ url: URL) -> Bool {
        let backup = url.appendingPathExtension("corrupt-\(UUID().uuidString)")
        return (try? FileManager.default.moveItem(at: url, to: backup)) != nil
    }

    /// `quarantine` で退避したファイル。
    public static func quarantinedFiles(of url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.sorted().map { directory.appendingPathComponent($0) }
    }

    /// `quarantine` で退避したファイルを消す。
    public static func removeQuarantined(_ url: URL) {
        for file in quarantinedFiles(of: url) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    public static func write<T: Encodable>(_ value: T, to fileURL: URL, encoder: JSONEncoder = JSONEncoder()) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: fileURL, options: .atomic)
    }
}
