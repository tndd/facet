import AppKit
import Foundation
import SwiftUI
import FacetCore

struct LauncherCommand: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let keywords: [String]
    let action: ActionKind

    enum ActionKind: Sendable {
        case openFacetSettings
        case toggleAppearance
        case toggleAntiSleep
        case lockScreen
        case startScreenSaver
        case openClipboardHistory
    }
}

enum LauncherResultKind: Identifiable {
    case app(IndexedApp)
    case file(SpotlightFileHit)
    case clipboard(ClipboardEntry)
    case command(LauncherCommand)

    var id: String {
        switch self {
        case .app(let app):       return app.id
        case .file(let hit):      return hit.id
        case .clipboard(let c):   return "clip:\(c.id.uuidString)"
        case .command(let cmd):   return cmd.id
        }
    }

    var title: String {
        switch self {
        case .app(let app):       return app.localizedName
        case .file(let hit):      return hit.name
        case .clipboard(let c):   return c.singleLinePreview
        case .command(let cmd):   return cmd.title
        }
    }

    var subtitle: String {
        switch self {
        case .app(let app):       return app.subtitle
        case .file(let hit):      return hit.parentDisplayPath
        case .clipboard(let c):
            let appLabel = c.sourceAppName ?? "クリップボード"
            let timeLabel = LauncherViewModel.relativeTimeString(from: c.copiedAt)
            return "\(appLabel) · \(timeLabel)"
        case .command(let cmd):   return cmd.subtitle
        }
    }

    var badgeText: String? {
        switch self {
        case .app(let app):
            switch app.kind {
            case .application:    return nil
            case .systemSetting:  return "設定"
            }
        case .file(let hit):      return hit.isDirectory ? "フォルダ" : "ファイル"
        case .clipboard:          return nil
        case .command:            return "Facet"
        }
    }

    var filePath: String? {
        switch self {
        case .app(let app):
            if case .application = app.kind { return app.path }
            return nil
        case .file(let hit):      return hit.path
        case .clipboard, .command: return nil
        }
    }
}

@MainActor
final class LauncherViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet {
            if query != oldValue {
                recomputeResults()
            }
        }
    }
    @Published var activeTab: LauncherSearchMode = .all {
        didSet {
            if activeTab != oldValue {
                selectedIndex = 0
                recomputeResults()
            }
        }
    }
    @Published var results: [LauncherResultKind] = []
    @Published var selectedIndex: Int = 0
    @Published var isSearchingFiles: Bool = false
    @Published var effectiveMode: LauncherSearchMode = .all
    @Published var lastSearchDurationUs: Double = 0
    @Published var maxVisibleResults: Int = 5 {
        didSet {
            if maxVisibleResults != oldValue {
                recomputeResults()
            }
        }
    }
    @Published var windowScale: Double = 1.0

    let appIndex: AppIndexService
    let fileSearch: SpotlightFileSearch
    let clipboardMonitor: ClipboardMonitor
    let frecency: FrecencyStore

    var onRequestExecute: ((LauncherResultKind, Bool) -> Void)?
    var onRequestClose: (() -> Void)?

    private var cachedFileHits: [SpotlightFileHit] = []
    private var lastFileQueryTerm: String = ""

    static let builtInCommands: [LauncherCommand] = [
        LauncherCommand(
            id: "cmd:facet.settings",
            title: "Facet 設定を開く",
            subtitle: "ダッシュボード・キー設定・バッテリー監視",
            symbol: "slider.horizontal.3",
            tint: .indigo,
            keywords: ["facet", "settings", "設定", "preferences"],
            action: .openFacetSettings
        ),
        LauncherCommand(
            id: "cmd:facet.clipboard",
            title: "クリップボード履歴を開く",
            subtitle: "最近コピーしたテキストを検索・ペースト",
            symbol: "doc.on.clipboard",
            tint: .teal,
            keywords: ["clipboard", "clip", "cb", "クリップボード", "履歴", "copy"],
            action: .openClipboardHistory
        ),
        LauncherCommand(
            id: "cmd:facet.appearance",
            title: "ライト / ダークモード切替",
            subtitle: "macOS の外観モードを即時切り替え",
            symbol: "circle.lefthalf.filled",
            tint: .orange,
            keywords: ["dark", "light", "appearance", "theme", "ダーク", "ライト", "外観"],
            action: .toggleAppearance
        ),
        LauncherCommand(
            id: "cmd:facet.antisleep",
            title: "スリープ防止を切替",
            subtitle: "Facet Anti-Sleep のオン / オフ",
            symbol: "bolt.shield.fill",
            tint: .green,
            keywords: ["sleep", "antisleep", "awake", "caffeine", "スリープ", "防止"],
            action: .toggleAntiSleep
        ),
        LauncherCommand(
            id: "cmd:facet.lock",
            title: "画面をロック",
            subtitle: "macOS を即座にロック画面へ",
            symbol: "lock.fill",
            tint: .blue,
            keywords: ["lock", "screen", "ロック"],
            action: .lockScreen
        ),
        LauncherCommand(
            id: "cmd:facet.screensaver",
            title: "スクリーンセーバーを起動",
            subtitle: "ScreenSaverEngine を開始",
            symbol: "sparkles.tv",
            tint: .purple,
            keywords: ["screensaver", "saver", "スクリーンセーバー"],
            action: .startScreenSaver
        )
    ]

    init(
        appIndex: AppIndexService,
        fileSearch: SpotlightFileSearch,
        clipboardMonitor: ClipboardMonitor,
        frecency: FrecencyStore,
        maxVisibleResults: Int = 5,
        windowScale: Double = 1.0
    ) {
        self.appIndex = appIndex
        self.fileSearch = fileSearch
        self.clipboardMonitor = clipboardMonitor
        self.frecency = frecency
        self.maxVisibleResults = max(3, min(12, maxVisibleResults))
        self.windowScale = max(0.75, min(1.4, windowScale))
    }

    var selectedResult: LauncherResultKind? {
        guard results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }

    func prepareForOpen(initialMode: LauncherSearchMode) {
        clipboardMonitor.checkNow()
        fileSearch.cancel()
        cachedFileHits = []
        lastFileQueryTerm = ""
        isSearchingFiles = false
        query = ""
        activeTab = initialMode
        selectedIndex = 0
        recomputeResults()
    }

    func cleanupOnClose() {
        fileSearch.cancel()
        isSearchingFiles = false
        frecency.flush()
    }

    func cycleTab() {
        switch activeTab {
        case .all, .files:
            fileSearch.cancel()
            cachedFileHits = []
            lastFileQueryTerm = ""
            isSearchingFiles = false
            query = ""
            activeTab = .clipboard
            selectedIndex = 0
        case .clipboard:
            returnToAllMode()
        }
    }

    /// Exits Files / Clipboard sub-mode and returns cleanly to the main All launcher mode.
    func returnToAllMode() {
        fileSearch.cancel()
        cachedFileHits = []
        lastFileQueryTerm = ""
        isSearchingFiles = false
        query = ""
        activeTab = .all
        selectedIndex = 0
        recomputeResults()
    }

    func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let count = results.count
        selectedIndex = (selectedIndex + delta % count + count) % count
    }

    func activateSelected(alternate: Bool = false) {
        guard let item = selectedResult else { return }
        activate(item, alternate: alternate)
    }

    func activate(index: Int, alternate: Bool = false) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
        activate(results[index], alternate: alternate)
    }

    func activate(_ item: LauncherResultKind, alternate: Bool = false) {
        if case .command(let cmd) = item, case .openClipboardHistory = cmd.action {
            query = ""
            activeTab = .clipboard
            return
        }
        onRequestExecute?(item, alternate)
    }

    func deleteSelectedClipboardEntry() {
        guard let item = selectedResult, case .clipboard(let entry) = item else { return }
        clipboardMonitor.remove(id: entry.id)
        recomputeResults()
    }

    func icon(for item: LauncherResultKind) -> NSImage? {
        switch item {
        case .app(let app):
            return appIndex.icon(forPath: app.path)
        case .file(let hit):
            return appIndex.icon(forPath: hit.path)
        case .clipboard(let entry):
            if let bid = entry.sourceBundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return appIndex.icon(forPath: url.path)
            }
            return nil
        case .command:
            return nil
        }
    }

    func recomputeResults() {
        let startTime = ProcessInfo.processInfo.systemUptime
        let parsed = ParsedLauncherQuery.parse(query, forcedMode: activeTab == .all ? nil : activeTab)
        effectiveMode = parsed.mode

        switch parsed.mode {
        case .clipboard:
            fileSearch.cancel()
            isSearchingFiles = false
            let hits = clipboardMonitor.store.search(query: parsed.term)
            results = hits.map { .clipboard($0) }
            clampSelection()

        case .files:
            let term = parsed.term
            let fileLimit = max(maxVisibleResults, 8)
            if term.count < 2 {
                fileSearch.cancel()
                cachedFileHits = []
                lastFileQueryTerm = ""
                isSearchingFiles = false
                results = []
                selectedIndex = 0
            } else {
                if term == lastFileQueryTerm {
                    results = Array(cachedFileHits.prefix(maxVisibleResults).map { .file($0) })
                } else {
                    triggerSpotlightSearch(term: term, limit: fileLimit, appendTo: [])
                }
                clampSelection()
            }

        case .all:
            let inMemory = matchAppsAndCommands(term: parsed.term)
            if parsed.term.count >= 2 && inMemory.count < min(3, maxVisibleResults) {
                let remaining = max(1, maxVisibleResults - inMemory.count)
                // Sparse app matches -> automatically supplement with Spotlight file results
                if parsed.term == lastFileQueryTerm && !cachedFileHits.isEmpty {
                    results = inMemory + cachedFileHits.prefix(remaining).map { .file($0) }
                } else {
                    results = inMemory
                    triggerSpotlightSearch(term: parsed.term, limit: remaining, appendTo: inMemory)
                }
            } else {
                fileSearch.cancel()
                isSearchingFiles = false
                results = inMemory
            }
            clampSelection()
        }

        lastSearchDurationUs = (ProcessInfo.processInfo.systemUptime - startTime) * 1_000_000.0
    }

    private func triggerSpotlightSearch(term: String, limit: Int, appendTo base: [LauncherResultKind]) {
        isSearchingFiles = true
        let expectedQuery = query
        let expectedTab = activeTab
        fileSearch.search(term: term, limit: limit, debounceMs: 90) { [weak self] hits in
            Task { @MainActor in
                guard let self else { return }
                guard self.query == expectedQuery, self.activeTab == expectedTab else { return }
                self.cachedFileHits = hits
                self.lastFileQueryTerm = term
                self.isSearchingFiles = false
                if base.isEmpty {
                    self.results = Array(hits.prefix(self.maxVisibleResults).map { .file($0) })
                } else {
                    self.results = Array((base + hits.map { .file($0) }).prefix(self.maxVisibleResults))
                }
                self.clampSelection()
            }
        }
    }

    private func matchAppsAndCommands(term: String) -> [LauncherResultKind] {
        let now = Date()
        let apps = appIndex.snapshot()

        if term.isEmpty {
            let cap = maxVisibleResults
            let appCap = max(1, cap - 1)
            // Empty query: show top frecency apps (or popular defaults) + quick Facet actions
            let topIDs = frecency.topIDs(limit: appCap, now: now)
            var items: [LauncherResultKind] = []
            var seen = Set<String>()

            if !topIDs.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
                for id in topIDs where items.count < appCap {
                    if let app = byID[id], seen.insert(app.id).inserted {
                        items.append(.app(app))
                    }
                }
            }

            if items.count < appCap {
                let defaultPreferred = ["Safari", "Terminal", "Finder", "System Settings", "Activity Monitor", "Notes"]
                for name in defaultPreferred where items.count < appCap {
                    if let app = apps.first(where: { $0.name == name }), seen.insert(app.id).inserted {
                        items.append(.app(app))
                    }
                }
            }

            // Fill remaining slot(s) with handy Facet commands up to maxVisibleResults
            for cmd in Self.builtInCommands where items.count < cap {
                items.append(.command(cmd))
            }
            return items
        }

        var scored: [(item: LauncherResultKind, score: Int)] = []
        scored.reserveCapacity(16)

        for app in apps {
            if let s = FuzzyMatcher.bestScore(query: term, candidates: app.searchCandidates) {
                let kindBonus: Int
                switch app.kind {
                case .application:   kindBonus = 120
                case .systemSetting: kindBonus = 0
                }
                let total = s + kindBonus + frecency.bonus(for: app.id, now: now)
                scored.append((.app(app), total))
            }
        }

        for cmd in Self.builtInCommands {
            let candidates = [cmd.title] + cmd.keywords
            if let s = FuzzyMatcher.bestScore(query: term, candidates: candidates) {
                let total = s + 60 + frecency.bonus(for: cmd.id, now: now)
                scored.append((.command(cmd), total))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }

        return Array(scored.prefix(maxVisibleResults).map(\.item))
    }

    private func clampSelection() {
        if results.isEmpty {
            selectedIndex = 0
        } else if selectedIndex >= results.count {
            selectedIndex = results.count - 1
        }
    }

    nonisolated static func relativeTimeString(from date: Date, now: Date = Date()) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        if secs < 15 { return "たった今" }
        if secs < 60 { return "\(secs)秒前" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)分前" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)時間前" }
        let days = hours / 24
        return "\(days)日前"
    }
}
