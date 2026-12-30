import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper that snapshots WAL-mode databases (like macOS Powerlog)
/// into a temporary directory so uncommitted `-wal` pages are safely readable by non-root callers.
internal final class SQLiteSnapshotReader {
    private var db: OpaquePointer?
    private var tempDir: URL?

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

        func string(_ col: Int32) -> String? {
            guard let cStr = sqlite3_column_text(stmt, col) else { return nil }
            return String(cString: cStr)
        }
    }

    internal enum Binding {
        case double(Double)
    }

    private static let cleanupOnce: Void = {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) {
            let cutoff = Date().addingTimeInterval(-300)
            for item in items where item.lastPathComponent.hasPrefix("facet-pl-") {
                let mtime = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mtime < cutoff {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }()

    private static func percentEncodeURIPath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
    }

    /// Opens `path` read-only. When `includeWAL` is true and a `-wal` sidecar exists,
    /// copies the DB + `-wal` (never `-shm`) into a short-lived temp directory so SQLite can cleanly
    /// reconstruct `-shm` in the temp dir, validate readability immediately, and fall back to `immutable=1` on failure.
    internal init?(path: String, includeWAL: Bool = true) {
        _ = Self.cleanupOnce
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: path) else { return nil }

        let walPath = path + "-wal"
        let hasReadableWAL = includeWAL && fm.isReadableFile(atPath: walPath)

        if hasReadableWAL, let dir = Self.copyWithSidecars(basePath: path) {
            let copiedDB = dir.appendingPathComponent("snapshot.db").path
            let uri = "file:\(Self.percentEncodeURIPath(copiedDB))"
            var handle: OpaquePointer?
            // Open temp copy read-write so SQLite can rebuild -shm / recover WAL cleanly, then lock query_only.
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
            if sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle {
                self.db = handle
                self.tempDir = dir
                // Force eager WAL validation so corrupt/torn snapshots immediately fall back to immutable=1.
                var valid = false
                if sqlite3_exec(handle, "PRAGMA query_only = ON;", nil, nil, nil) == SQLITE_OK {
                    valid = self.query("SELECT 1 FROM sqlite_master LIMIT 1;") { _ in }
                }
                if valid {
                    return
                }
                sqlite3_close(handle)
                self.db = nil
                self.tempDir = nil
            } else if let handle {
                sqlite3_close(handle)
            }
            try? fm.removeItem(at: dir)
        }

        // Fallback: direct immutable read (works even if temp copy fails or no WAL exists)
        let uri = "file:\(Self.percentEncodeURIPath(path))?mode=ro&immutable=1"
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
            }
        }

        let row = Row(stmt: stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                body(row)
            } else {
                return rc == SQLITE_DONE
            }
        }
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
            // Never copy `-shm` from a live DB; let SQLite rebuild it cleanly from `-wal` in our temp dir.
            for suffix in ["", "-wal"] {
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
