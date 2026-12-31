import Foundation

public enum AtomicJSONStore {
    public static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    public static func write<T: Encodable>(_ value: T, to fileURL: URL, encoder: JSONEncoder = JSONEncoder()) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: fileURL, options: .atomic)
    }
}
