import Foundation

// MARK: - Clipboard History Store (Pure Core, Memory-Bounded, Deduplicating)

public struct ClipboardEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let copiedAt: Date
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let singleLinePreview: String
    public let lineCount: Int
    public let characterCount: Int

    enum CodingKeys: String, CodingKey {
        case id, text, copiedAt, sourceAppName, sourceBundleID
    }

    public init(
        id: UUID = UUID(),
        text: String,
        copiedAt: Date = Date(),
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil
    ) {
        self.id = id
        self.text = text
        self.copiedAt = copiedAt
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        let stats = Self.computeMetadata(for: text)
        self.singleLinePreview = stats.preview
        self.lineCount = stats.lines
        self.characterCount = stats.chars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let text = try c.decode(String.self, forKey: .text)
        let copiedAt = try c.decode(Date.self, forKey: .copiedAt)
        let sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        let sourceBundleID = try c.decodeIfPresent(String.self, forKey: .sourceBundleID)
        self.init(id: id, text: text, copiedAt: copiedAt, sourceAppName: sourceAppName, sourceBundleID: sourceBundleID)
    }

    public static func == (lhs: ClipboardEntry, rhs: ClipboardEntry) -> Bool {
        lhs.id == rhs.id
            && lhs.text == rhs.text
            && lhs.copiedAt == rhs.copiedAt
            && lhs.sourceAppName == rhs.sourceAppName
            && lhs.sourceBundleID == rhs.sourceBundleID
    }

    private static func computeMetadata(for text: String) -> (preview: String, lines: Int, chars: Int) {
        // Single-pass scan for preview (capped at 140 chars), lineCount, and characterCount
        // instead of 3x full-string replacingOccurrences on up to 256 KB on every SwiftUI row render.
        var preview = ""
        preview.reserveCapacity(144)
        var previewCount = 0
        var truncated = false
        var started = false
        var lines = 1
        var chars = 0

        for ch in text {
            chars += 1
            if ch == "\n" || ch == "\r\n" {
                lines += 1
            }
            if !truncated {
                let isBreakOrTab = (ch == "\n" || ch == "\r" || ch == "\r\n" || ch == "\t")
                if !started {
                    if isBreakOrTab || ch.isWhitespace { continue }
                    started = true
                }
                if previewCount < 140 {
                    preview.append(isBreakOrTab ? " " : ch)
                    previewCount += 1
                } else if !isBreakOrTab && !ch.isWhitespace {
                    truncated = true
                }
            }
        }
        while let last = preview.last, last.isWhitespace {
            preview.removeLast()
        }
        if truncated {
            preview.append("…")
        }
        return (preview, lines, chars)
    }
}

public final class ClipboardHistoryStore {
    public static let maxStoredBytes = 256 * 1024

    public private(set) var entries: [ClipboardEntry] = []
    public var maxItems: Int {
        didSet {
            maxItems = max(10, min(200, maxItems))
            trimIfNeeded()
        }
    }

    private let fileURL: URL?
    private let ioQueue = DispatchQueue(label: "facet.launcher.clipboard.io", qos: .utility)
    private let stateLock = NSLock()
    private var dirty = false
    public private(set) var persistenceFailed = false
    private var readBlocked = false

    public init(maxItems: Int = 50, url: URL? = nil) {
        self.maxItems = max(10, min(200, maxItems))
        self.fileURL = url
        load()
    }

    /// Records copied text. Skips whitespace-only strings and oversized blobs (>256 KB).
    /// Deduplicates by moving an existing identical entry to the top.
    @discardableResult
    public func record(
        text: String,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        now: Date = Date()
    ) -> Bool {
        guard text.utf8.count <= Self.maxStoredBytes else { return false }
        guard text.contains(where: { !$0.isWhitespace }) else { return false }

        if let first = entries.first, first.text == text {
            return false
        }
        if let existingIdx = entries.firstIndex(where: { $0.text == text }) {
            entries.remove(at: existingIdx)
        }
        entries.insert(
            ClipboardEntry(text: text, copiedAt: now, sourceAppName: sourceAppName, sourceBundleID: sourceBundleID),
            at: 0
        )
        trimIfNeeded()
        setDirty(true)
        return true
    }

    public func search(query: String) -> [ClipboardEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return entries }
        return entries.filter { entry in
            entry.text.range(of: q, options: .caseInsensitive) != nil
                || (entry.sourceAppName?.range(of: q, options: .caseInsensitive) != nil)
        }
    }

    public func remove(id: UUID) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries.remove(at: idx)
            setDirty(true)
        }
    }

    public func clear() {
        // 退避した破損ファイルにもコピー内容が残るため、消去の対象にする。
        if let fileURL { AtomicJSONStore.removeQuarantined(fileURL) }
        let hadBlocked = readBlocked
        guard !entries.isEmpty || hadBlocked else { return }
        entries.removeAll()
        readBlocked = false
        setDirty(true)
        flush()
    }

    private func isDirty() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dirty
    }

    private func setDirty(_ value: Bool) {
        stateLock.lock()
        dirty = value
        stateLock.unlock()
    }

    /// Asynchronous off-main-thread flush for periodic/debounced saves so up to 50 MB JSON never stalls UI.
    public func flushAsync() {
        guard isDirty(), let fileURL, !readBlocked else { return }
        let snapshot = entries
        setDirty(false)
        ioQueue.async { [weak self] in
            do {
                try AtomicJSONStore.write(snapshot, to: fileURL)
                self?.stateLock.lock()
                self?.persistenceFailed = false
                self?.stateLock.unlock()
            } catch {
                self?.stateLock.lock()
                self?.dirty = true
                self?.persistenceFailed = true
                self?.stateLock.unlock()
                NSLog("履歴の保存失敗 (%ld)", (error as NSError).code)
            }
        }
    }

    public func flush() {
        // Wait for any in-flight async flush so failed writes restore `dirty = true` before checking.
        ioQueue.sync {}
        guard isDirty(), let fileURL, !readBlocked else { return }
        let snapshot = entries
        var failed = false
        ioQueue.sync {
            do {
                try AtomicJSONStore.write(snapshot, to: fileURL)
            } catch {
                failed = true
                NSLog("履歴の保存失敗 (%ld)", (error as NSError).code)
            }
        }
        stateLock.lock()
        if !failed {
            dirty = false
        }
        persistenceFailed = failed
        stateLock.unlock()
    }

    private func trimIfNeeded() {
        if entries.count > maxItems {
            entries.removeLast(entries.count - maxItems)
            // 上限を下げて外れた項目を、保存済みのファイルにも残さない。
            setDirty(true)
        }
    }

    private func load() {
        guard let fileURL else { return }
        let data: Data
        do {
            guard let value = try AtomicJSONStore.read(fileURL) else { return }
            data = value
        } catch {
            readBlocked = true
            persistenceFailed = true
            return
        }
        if let decoded = try? JSONDecoder().decode([ClipboardEntry].self, from: data) {
            entries = Array(decoded.prefix(maxItems))
        } else if !AtomicJSONStore.quarantine(fileURL) {
            readBlocked = true
            persistenceFailed = true
        }
    }
}
