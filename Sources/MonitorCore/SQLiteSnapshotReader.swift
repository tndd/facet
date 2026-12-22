import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper that snapshots WAL-mode databases (like macOS Powerlog)
/// into a temporary directory so uncommitted `-wal` pages are safely readable by non-root callers.
internal final class SQLiteSnapshotReader {
    private var db: OpaquePointer?
    private let tempDir: URL?

    internal struct Row {
        let stmt: OpaquePointer

        func double(_ col: Int32) -> Double {
            sqlite3_column_double(stmt, col)
        }

        func optionalDouble(_ col: Int32) -> Double? {
            sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, col)
        }

        func int(_ col: Int32) -> Int {
            Int(sqlite3_column_int64(stmt, col))
        }

        func optionalInt(_ col: Int32) -> Int? {
            sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, col))
        }

        func string(_ col: Int32) -> String? {
            guard let cStr = sqlite3_column_text(stmt, col) else { return nil }
            return String(cString: cStr)
        }
    }

    internal enum Binding {
        case double(Double)
        case int(Int64)
        case text(String)
    }

    /// Opens `path` read-only. When `includeWAL` is true and a `-wal` sidecar exists,
    /// copies the DB + `-wal` + `-shm` into a short-lived temp directory (APFS clonefile when on same volume)
    /// so SQLite can read recent WAL transactions without needing write permissions on the source directory.
    internal init?(path: String, includeWAL: Bool = true) {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: path) else { return nil }

        let walPath = path + "-wal"
        let hasReadableWAL = includeWAL && fm.isReadableFile(atPath: walPath)

        if hasReadableWAL, let dir = Self.copyWithSidecars(basePath: path) {
            let copiedDB = dir.appendingPathComponent("snapshot.db").path
            let uri = "file:\(copiedDB)?mode=ro"
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
            if sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle {
                self.db = handle
                self.tempDir = dir
                return
            }
            if let handle { sqlite3_close(handle) }
            try? fm.removeItem(at: dir)
        }

        // Fallback: direct immutable read (works even if temp copy fails or no WAL exists)
        let uri = "file:\(path)?mode=ro&immutable=1"
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        self.db = handle
        self.tempDir = nil
    }

    deinit {
        if let db { sqlite3_close(db) }
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    /// Executes a SELECT statement and invokes `body` for each returned row.
    @discardableResult
    internal func query(_ sql: String, bindings: [Binding] = [], _ body: (Row) -> Void) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        for (index, binding) in bindings.enumerated() {
            let pos = Int32(index + 1)
            switch binding {
            case .double(let v):
                sqlite3_bind_double(stmt, pos, v)
            case .int(let v):
                sqlite3_bind_int64(stmt, pos, v)
            case .text(let s):
                sqlite3_bind_text(stmt, pos, (s as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }

        let row = Row(stmt: stmt)
        while sqlite3_step(stmt) == SQLITE_ROW {
            body(row)
        }
        return true
    }

    internal func scalarDouble(_ sql: String, bindings: [Binding] = []) -> Double? {
        var out: Double?
        query(sql, bindings: bindings) { row in
            if out == nil { out = row.optionalDouble(0) }
        }
        return out
    }

    private static func copyWithSidecars(basePath: String) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("facet-pl-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let src = basePath + suffix
                if fm.fileExists(atPath: src), fm.isReadableFile(atPath: src) {
                    let dst = dir.appendingPathComponent("snapshot.db" + suffix)
                    try fm.copyItem(atPath: src, toPath: dst.path)
                }
            }
            return dir
        } catch {
            try? fm.removeItem(at: dir)
            return nil
        }
    }
}
