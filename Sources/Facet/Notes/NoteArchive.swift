import FacetCore
import Foundation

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

    func save(_ snapshot: NotesSnapshot, forceBackup: Bool = false) -> Bool {
        guard saved != snapshot else { return true }
        do {
            guard try AtomicJSONStore.read(url) == original else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            if let original, !recovered, (forceBackup || lastBackupTime == 0 || (now - lastBackupTime) >= 60.0) {
                try original.write(to: previous, options: .atomic)
                lastBackupTime = now
            }
            let data = try encoder.encode(snapshot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            original = data
            saved = snapshot
            recovered = false
            return true
        } catch {
            return false
        }
    }
}
