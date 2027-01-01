import FacetCore
import Foundation

/// 読み込んだ後に、保存先のファイルがほかで書き換えられた状態。
struct NoteConflict: Equatable {
    /// 書き換えられた内容をメモとして読めるか。
    let externalIsReadable: Bool
}

enum NoteSaveResult: Equatable {
    case saved
    case failed
    case conflict(NoteConflict)
}

/// 読み込み後は直列の保存キューだけで操作する。原本が外部で変わった場合も保護する。
final class NoteArchive: @unchecked Sendable {
    let url: URL
    private var previous: URL { url.appendingPathExtension("previous") }
    private var original: Data?
    private var saved: NotesSnapshot?
    private(set) var recovered = false
    private var lastBackupTime: TimeInterval = 0
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    init(url: URL) { self.url = url }

    func load() throws -> NotesDocument {
        original = try AtomicJSONStore.read(url)
        let document: NotesDocument
        if let original {
            do {
                document = NotesDocument(snapshot: try NotesSnapshot.decodeFlexible(from: original))
            } catch {
                let backup = try Data(contentsOf: previous)
                document = NotesDocument(snapshot: try NotesSnapshot.decodeFlexible(from: backup))
                try original.write(to: url.appendingPathExtension("corrupt-" + UUID().uuidString), options: .atomic)
                recovered = true
            }
        } else {
            document = NotesDocument()
        }
        saved = document.snapshot
        return document
    }

    func save(_ snapshot: NotesSnapshot, forceBackup: Bool = false) -> NoteSaveResult {
        guard saved != snapshot else { return .saved }
        do {
            // 消されただけなら失う内容がないので、そのまま書き直す。
            if let current = try AtomicJSONStore.read(url), current != original {
                let readable = (try? NotesSnapshot.decodeFlexible(from: current)) != nil
                return .conflict(NoteConflict(externalIsReadable: readable))
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let original, !recovered, (forceBackup || lastBackupTime == 0 || (now - lastBackupTime) >= 60.0) {
                try original.write(to: previous, options: .atomic)
                lastBackupTime = now
            }
            try write(snapshot)
            return .saved
        } catch {
            return .failed
        }
    }

    /// 書き換えられた内容を別名で残し、`snapshot` で上書きする。
    /// - Returns: 残したファイル。
    func overwriteExternal(with snapshot: NotesSnapshot) throws -> URL? {
        let aside = try AtomicJSONStore.read(url).map(setAside)
        try write(snapshot)
        return aside
    }

    /// `snapshot` を別名で残し、書き換えられた内容を読み込む。
    func adoptExternal(settingAside snapshot: NotesSnapshot) throws -> (document: NotesDocument, aside: URL) {
        let current = try Data(contentsOf: url)
        let document = NotesDocument(snapshot: try NotesSnapshot.decodeFlexible(from: current))
        let aside = try setAside(encoder.encode(snapshot))
        original = current
        saved = document.snapshot
        recovered = false
        return (document, aside)
    }

    private func write(_ snapshot: NotesSnapshot) throws {
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        original = data
        saved = snapshot
        recovered = false
    }

    private func setAside(_ data: Data) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent
        let name = "\(base)-conflict-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8)).json"
        let file = url.deletingLastPathComponent().appendingPathComponent(name)
        try data.write(to: file, options: .atomic)
        return file
    }
}
