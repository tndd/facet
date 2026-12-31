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
        case openNotesBoard
        case openQuickTerminal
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
        case .file(let hit):      return hit.isApplication ? "アプリ" : (hit.isDirectory ? "フォルダ" : "ドキュメント")
        case .clipboard:          return nil
        case .command:            return "Facet"
        }
    }

    var canRevealInFinder: Bool {
        filePath != nil
    }

    var isApplication: Bool {
        switch self {
        case .app(let app):
            if case .application = app.kind { return true }
            return false
        case .file(let hit): return hit.isApplication
        default: return false
        }
    }

    var diagnostic: String {
        switch self {
        case .app(let app): return app.origin + " · " + app.path
        case .file(let hit): return hit.origin + " · " + hit.path
        default: return title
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
            if query != oldValue && !isBatchUpdating {
                if !isApplyingCompletion && !terminalCompletions.isEmpty {
                    clearTerminalCompletions()
                }
                recomputeResults()
            }
        }
    }
    @Published var activeTab: LauncherSearchMode = .all {
        didSet {
            if activeTab != oldValue && !isBatchUpdating {
                selectedIndex = 0
                recomputeResults()
            }
        }
    }
    @Published var results: [LauncherResultKind] = []
    @Published var selectedIndex: Int = 0
    @Published var isSearchingFiles: Bool = false
    @Published var effectiveMode: LauncherSearchMode = .all {
        didSet {
            if effectiveMode != oldValue {
                onModeChanged?(oldValue, effectiveMode)
            }
        }
    }
    @Published var quickNoteColor: NoteColor = .neutral
    var quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes
    @Published var maxVisibleResults: Int = 5 {
        didSet {
            if maxVisibleResults != oldValue {
                recomputeResults()
            }
        }
    }
    @Published var windowScale: Double = 1.0
    @Published var widthScale: Double = 1.0
    @Published var backdropOpacity: Double = 0.45
    @Published var terminalWidth: Double = 820
    @Published var terminalHeight: Double = 520
    /// Explicit panel dimensions driven during terminal mode and smooth morph transitions.
    @Published var morphWidth: CGFloat?
    @Published var morphHeight: CGFloat?
    @Published var isCommandHeld: Bool = false
    @Published var copiedEntryID: UUID?
    @Published var terminalCompletions: [TerminalCompletionCandidate] = []
    @Published var terminalCompletionIndex: Int = 0

    let appIndex: AppIndexService
    let fileSearch: SpotlightFileSearch
    let clipboardMonitor: ClipboardMonitor
    let frecency: FrecencyStore
    let terminalSession = TerminalSession()

    var onRequestExecute: ((LauncherResultKind, Bool) -> Void)?
    var onRequestHide: (() -> Void)?
    var onModeChanged: ((LauncherSearchMode, LauncherSearchMode) -> Void)?
    var onDidCopyClipboardEntry: ((ClipboardEntry) -> Void)?

    private var copiedFeedbackGeneration: Int = 0

    private var cachedFileHits: [SpotlightFileHit] = []
    private var lastFileQueryTerm: String = ""
    private var isBatchUpdating: Bool = false
    private var isTerminalSessionActive: Bool = false
    private var terminalHistoryIndex: Int?
    private var terminalDraftBeforeHistory: String = ""
    private var isApplyingCompletion: Bool = false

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
            id: "cmd:facet.notesboard",
            title: "メモボードを開く",
            subtitle: "保存したメモの閲覧・検索・付箋表示",
            symbol: "note.text",
            tint: .yellow,
            keywords: ["note", "notes", "board", "keep", "memo", "メモ", "付箋", "付箋ボード", "メモ一覧"],
            action: .openNotesBoard
        ),
        LauncherCommand(
            id: "cmd:facet.terminal",
            title: "クイックターミナルを開く",
            subtitle: "使い捨ての Warp 風ターミナル（t + Space）",
            symbol: "terminal.fill",
            tint: .teal,
            keywords: ["terminal", "shell", "zsh", "bash", "cli", "warp", "ターミナル", "シェル"],
            action: .openQuickTerminal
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
        windowScale: Double = 1.0,
        widthScale: Double = 1.0,
        backdropOpacity: Double = 0.45,
        terminalWidth: Double = 820,
        terminalHeight: Double = 520,
        quickNotePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes
    ) {
        self.appIndex = appIndex
        self.fileSearch = fileSearch
        self.clipboardMonitor = clipboardMonitor
        self.frecency = frecency
        self.maxVisibleResults = max(3, min(12, maxVisibleResults))
        self.windowScale = max(0.75, min(1.4, windowScale))
        self.widthScale = max(0.7, min(1.5, widthScale))
        self.backdropOpacity = max(0.0, min(0.85, backdropOpacity))
        self.terminalWidth = max(540, min(1440, terminalWidth))
        self.terminalHeight = max(320, min(960, terminalHeight))
        self.quickNotePrefixes = quickNotePrefixes

        self.terminalSession.onRequestExit = { [weak self] in
            self?.returnToAllMode()
        }
    }

    var selectedResult: LauncherResultKind? {
        guard results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }

    func prepareForOpen(initialMode: LauncherSearchMode) {
        clipboardMonitor.checkNow()
        fileSearch.cancelAll()
        stopTerminalSession()
        cachedFileHits = []
        lastFileQueryTerm = ""
        isSearchingFiles = false
        quickNoteColor = .neutral
        isCommandHeld = false
        performBatchUpdate {
            query = ""
            activeTab = initialMode
            selectedIndex = 0
        }
    }

    func cleanupOnClose() {
        cancelValidation()
        fileSearch.cancelAll()
        stopTerminalSession()
        isSearchingFiles = false
        isCommandHeld = false
        frecency.flush()
    }

    func cycleTab() {
        switch activeTab {
        case .all, .files:
            fileSearch.cancelAll()
            cachedFileHits = []
            lastFileQueryTerm = ""
            isSearchingFiles = false
            performBatchUpdate {
                query = ""
                activeTab = .clipboard
                selectedIndex = 0
            }
        case .note, .terminal:
            // Preserve the user's draft in note / terminal mode
            break
        case .clipboard:
            returnToAllMode()
        }
    }

    /// Exits Files / Clipboard / Note / Terminal sub-mode and returns cleanly to the main All launcher mode.
    func returnToAllMode() {
        fileSearch.cancelAll()
        stopTerminalSession()
        cachedFileHits = []
        lastFileQueryTerm = ""
        isSearchingFiles = false
        quickNoteColor = .neutral
        performBatchUpdate {
            query = ""
            activeTab = .all
            selectedIndex = 0
        }
    }

    // MARK: - Disposable Quick Terminal Helpers

    func startTerminalSessionIfNeeded() {
        guard !isTerminalSessionActive else { return }
        isTerminalSessionActive = true
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let estCols = max(40, Int((terminalWidth - 28) / 7.8))
        let estRows = max(12, Int((terminalHeight - 74) / 17.0))
        terminalSession.start(cols: estCols, rows: estRows, isDark: isDark)
    }

    func stopTerminalSession() {
        if isTerminalSessionActive {
            isTerminalSessionActive = false
            terminalSession.terminate()
        }
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        clearTerminalCompletions()
    }

    func submitTerminalInput() {
        guard effectiveMode == .terminal else { return }
        clearTerminalCompletions()
        let raw = query
        if terminalSession.isCommandRunning {
            query = ""
            terminalSession.sendStdinLine(raw)
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = ""
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        terminalSession.executeCommand(raw)
    }

    func navigateTerminalHistory(delta: Int) {
        let history = terminalSession.commandHistory
        guard !history.isEmpty else { return }

        if delta < 0 { // Up (older)
            if let current = terminalHistoryIndex {
                let next = max(0, current - 1)
                terminalHistoryIndex = next
                query = history[next]
            } else {
                terminalDraftBeforeHistory = query
                let last = history.count - 1
                terminalHistoryIndex = last
                query = history[last]
            }
        } else if delta > 0 { // Down (newer)
            guard let current = terminalHistoryIndex else { return }
            if current + 1 < history.count {
                let next = current + 1
                terminalHistoryIndex = next
                query = history[next]
            } else {
                terminalHistoryIndex = nil
                query = terminalDraftBeforeHistory
            }
        }
    }

    func completeTerminalInput(reverse: Bool = false) {
        guard effectiveMode == .terminal, !terminalSession.isCommandRunning else { return }

        if !terminalCompletions.isEmpty {
            let count = terminalCompletions.count
            let delta = reverse ? -1 : 1
            let nextIdx = (terminalCompletionIndex + delta + count) % count
            terminalCompletionIndex = nextIdx
            applyCompletionSilently(terminalCompletions[nextIdx].replacement)
            return
        }

        let result = terminalSession.completions(for: query)
        guard !result.candidates.isEmpty else { return }

        if result.candidates.count == 1 {
            applyCompletionSilently(result.candidates[0].replacement)
            clearTerminalCompletions()
            return
        }

        terminalCompletions = result.candidates
        terminalCompletionIndex = 0
        if let common = result.commonInput, common != query {
            applyCompletionSilently(common)
        }
    }

    func applyTerminalCompletion(_ candidate: TerminalCompletionCandidate) {
        applyCompletionSilently(candidate.replacement)
        clearTerminalCompletions()
    }

    func clearTerminalCompletions() {
        if !terminalCompletions.isEmpty {
            terminalCompletions = []
            terminalCompletionIndex = 0
        }
    }

    private func applyCompletionSilently(_ text: String) {
        isApplyingCompletion = true
        query = text
        isApplyingCompletion = false
    }

    private func performBatchUpdate(_ updates: () -> Void) {
        isBatchUpdating = true
        updates()
        isBatchUpdating = false
        recomputeResults()
    }

    func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let count = results.count
        selectedIndex = (selectedIndex + delta % count + count) % count
    }

    func activateSelected(alternate: Bool = false) {
        // When an async validate() is in flight for the latest query, queue the Return press
        // instead of launching a stale candidate still displayed from the previous query.
        if validating {
            pendingReturn = alternate
            return
        }
        guard let item = selectedResult else { return }
        activate(item, alternate: alternate)
    }

    func activate(index: Int, alternate: Bool = false) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
        activate(results[index], alternate: alternate)
    }

    func activate(_ item: LauncherResultKind, alternate: Bool = false) {
        if let path = item.filePath {
            let generation = searchGeneration
            activation?.cancel()
            activation = Task { [weak self] in
                let valid = await Task.detached { LauncherPathUtilities.isAvailable(path) && (!item.isApplication || LauncherAppDiscovery.isLaunchable(path)) }.value
                guard let self, !Task.isCancelled, generation == searchGeneration else { return }
                if valid { onRequestExecute?(item, alternate) }
                else { invalidate(path) }
            }
            return
        }
        if case .command(let cmd) = item {
            if case .openClipboardHistory = cmd.action {
                performBatchUpdate {
                    query = ""
                    activeTab = .clipboard
                    selectedIndex = 0
                }
                return
            }
            if case .openQuickTerminal = cmd.action {
                performBatchUpdate {
                    query = ""
                    activeTab = .terminal
                    selectedIndex = 0
                }
                return
            }
        }
        onRequestExecute?(item, alternate)
    }

    func copyClipboardEntry(_ entry: ClipboardEntry) {
        clipboardMonitor.copyOnly(entry)
        copiedEntryID = entry.id
        copiedFeedbackGeneration += 1
        let gen = copiedFeedbackGeneration
        onDidCopyClipboardEntry?(entry)
        recomputeResults()

        // Keep the top (re-copied) item selected so the visual checkmark stays aligned.
        if let idx = results.firstIndex(where: {
            if case .clipboard(let e) = $0 { return e.text == entry.text }
            return false
        }) {
            selectedIndex = idx
            if case .clipboard(let top) = results[idx] {
                copiedEntryID = top.id
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.copiedFeedbackGeneration == gen else { return }
            self.copiedEntryID = nil
        }
    }

    func deleteSelectedClipboardEntry() {
        guard let item = selectedResult, case .clipboard(let entry) = item else { return }
        clipboardMonitor.remove(id: entry.id)
        recomputeResults()
    }

    private var bundleAppPathCache: [String: String] = [:]
    private var bundleAppMissing: Set<String> = []

    func clearAppIconLookupCache() {
        bundleAppPathCache.removeAll()
        bundleAppMissing.removeAll()
    }

    func icon(for item: LauncherResultKind) -> NSImage? {
        switch item {
        case .app(let app):
            return appIndex.icon(forPath: app.path)
        case .file(let hit):
            return appIndex.icon(forPath: hit.path)
        case .clipboard(let entry):
            guard let bid = entry.sourceBundleID else { return nil }
            if let path = bundleAppPathCache[bid] {
                return appIndex.icon(forPath: path)
            }
            if bundleAppMissing.contains(bid) {
                return nil
            }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                if bundleAppPathCache.count >= 256 { bundleAppPathCache.removeAll() }
                bundleAppPathCache[bid] = url.path
                return appIndex.icon(forPath: url.path)
            }
            if bundleAppMissing.count >= 256 { bundleAppMissing.removeAll() }
            bundleAppMissing.insert(bid)
            return nil
        case .command:
            return nil
        }
    }

    func recomputeResults() {
        cancelValidation(clearResults: false)
        let parsed = ParsedLauncherQuery.parse(
            query,
            forcedMode: activeTab == .all ? nil : activeTab,
            notePrefixes: quickNotePrefixes
        )

        // When entering a sub-mode via explicit prefix (" ", "'", "f ", "cb", "cb ", "clip ", "k "),
        // promote to that sticky mode and strip the prefix cleanly from the search box.
        if activeTab == .all && parsed.explicitPrefix && parsed.mode != .all {
            isBatchUpdating = true
            activeTab = parsed.mode
            query = parsed.term
            isBatchUpdating = false
        }

        effectiveMode = parsed.mode

        switch parsed.mode {
        case .terminal:
            fileSearch.cancelAll()
            isSearchingFiles = false
            results = []
            selectedIndex = 0
            startTerminalSessionIfNeeded()
            return

        case .note:
            fileSearch.cancelAll()
            isSearchingFiles = false
            results = []
            selectedIndex = 0
            return

        case .clipboard:
            fileSearch.cancelAll()
            isSearchingFiles = false
            let hits = clipboardMonitor.store.search(query: parsed.term)
            results = hits.map { .clipboard($0) }
            clampSelection()

        case .files:
            fileSearch.cancelAppSearch()
            let term = parsed.term
            let tokens = SpotlightQueryHelper.parseFileSearchTokens(term)
            let candidatePoolLimit = max(maxVisibleResults * 4, 40)
            if term.count < 2 || tokens.isEmpty {
                fileSearch.cancel()
                cachedFileHits = []
                lastFileQueryTerm = ""
                isSearchingFiles = false
                results = []
                selectedIndex = 0
            } else {
                if term == lastFileQueryTerm {
                    validate(rankFileHits(mergeWithKnownFiles(cachedFileHits, tokens: tokens), term: term, tokens: tokens))
                } else {
                    // Instant 0ms path: cache hit or Alfred-style known-file hints + local refinement while Spotlight runs
                    if let cached = fileSearch.cachedResults(for: term) {
                        cachedFileHits = cached
                        lastFileQueryTerm = term
                        isSearchingFiles = false
                        validate(rankFileHits(mergeWithKnownFiles(cached, tokens: tokens), term: term, tokens: tokens))
                    } else {
                        var instantPool = matchKnownFiles(tokens: tokens)
                        if !lastFileQueryTerm.isEmpty && term.lowercased().hasPrefix(lastFileQueryTerm.lowercased()) {
                            let narrowed = cachedFileHits.filter {
                                SpotlightQueryHelper.rankFileHitIfMatching(
                                    name: $0.name,
                                    path: $0.path,
                                    isDirectory: $0.isDirectory,
                                    tokens: tokens
                                ) != nil
                            }
                            if !narrowed.isEmpty {
                                var seen = Set(instantPool.map(\.path))
                                for hit in narrowed where seen.insert(hit.path).inserted {
                                    instantPool.append(hit)
                                }
                            }
                        }
                        validate(rankFileHits(instantPool, term: term, tokens: tokens))
                        triggerSpotlightSearch(term: term, tokens: tokens, limit: candidatePoolLimit)
                    }
                }
                clampSelection()
            }

        case .all:
            // Instant 0ms in-memory matching (standard apps, session-cached custom apps, settings, commands),
            // augmented asynchronously by an on-demand Spotlight `.app` lane for custom bundles like `dist/*.app`.
            fileSearch.cancel()
            isSearchingFiles = false
            validate(matchAppsAndCommands(term: parsed.term))
            if parsed.term.count >= 2 {
                triggerSpotlightAppSearch(term: parsed.term)
            } else {
                fileSearch.cancelAppSearch()
            }
            clampSelection()
        }
    }

    private func triggerSpotlightSearch(term: String, tokens: [String], limit: Int) {
        isSearchingFiles = true
        let generation = searchGeneration
        let expectedQuery = query
        let expectedTab = activeTab
        fileSearch.search(term: term, limit: limit, debounceMs: 65) { [weak self] hits in
            Task { @MainActor in
                guard let self else { return }
                guard generation == self.searchGeneration, self.query == expectedQuery, self.activeTab == expectedTab else { return }
                self.cachedFileHits = hits
                self.lastFileQueryTerm = term
                self.isSearchingFiles = false
                let merged = self.mergeWithKnownFiles(hits, tokens: tokens)
                self.validate(self.rankFileHits(merged, term: term, tokens: tokens))
                self.clampSelection()
            }
        }
    }

    /// Instant 0ms Alfred-style Knowledge lookup against previously opened file/folder paths in `FrecencyStore`.
    private func matchKnownFiles(tokens: [String]) -> [SpotlightFileHit] {
        guard !tokens.isEmpty else { return [] }
        var hits: [SpotlightFileHit] = []
        for entry in frecency.knownFilePaths() {
            let path = entry.path
            if SpotlightQueryHelper.isExcludedSpotlightPath(path) { continue }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let name = url.lastPathComponent
            guard SpotlightQueryHelper.rankFileHitIfMatching(
                name: name,
                path: path,
                isDirectory: false,
                tokens: tokens
            ) != nil else {
                continue
            }
            let isApp = url.pathExtension.lowercased() == "app"
            let parent = LauncherPathUtilities.abbreviatePath(url.deletingLastPathComponent().path)
            hits.append(
                SpotlightFileHit(
                    id: "file:\(path)",
                    name: name,
                    path: path,
                    parentDisplayPath: parent,
                    isDirectory: false,
                    isApplication: isApp,
                    lastUsedDate: entry.lastUsed, origin: "起動履歴"
                )
            )
        }
        return hits
    }

    private func mergeWithKnownFiles(_ hits: [SpotlightFileHit], tokens: [String]) -> [SpotlightFileHit] {
        let known = matchKnownFiles(tokens: tokens)
        guard !known.isEmpty else { return hits }
        var seen = Set(hits.map(\.path))
        var merged = hits
        for item in known where seen.insert(item.path).inserted {
            merged.append(item)
        }
        return merged
    }

    private func triggerSpotlightAppSearch(term: String) {
        let generation = searchGeneration
        let expectedQuery = query
        let expectedTab = activeTab
        fileSearch.searchApplications(term: term, debounceMs: 80) { [weak self] didDiscoverNew in
            guard didDiscoverNew else { return }
            Task { @MainActor in
                guard let self else { return }
                guard generation == self.searchGeneration, self.query == expectedQuery, self.activeTab == expectedTab, self.effectiveMode == .all else { return }
                self.validate(self.matchAppsAndCommands(term: term))
                self.clampSelection()
            }
        }
    }

    private func rankFileHits(_ hits: [SpotlightFileHit], term: String, tokens: [String]) -> [LauncherResultKind] {
        let now = Date()
        var scored: [(hit: SpotlightFileHit, score: Int)] = []
        scored.reserveCapacity(hits.count)

        for hit in hits {
            let frecBonus = frecency.bonus(for: hit.id, query: term, now: now)
            guard let score = SpotlightQueryHelper.rankFileHitIfMatching(
                name: hit.name,
                path: hit.path,
                isDirectory: hit.isDirectory,
                tokens: tokens,
                lastUsedDate: hit.lastUsedDate,
                frecencyBonus: frecBonus,
                now: now
            ) else {
                continue
            }
            scored.append((hit, score))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.hit.name.localizedCaseInsensitiveCompare(rhs.hit.name) == .orderedAscending
        }

        return scored.map { .file($0.hit) }
    }

    private func matchAppsAndCommands(term: String) -> [LauncherResultKind] {
        let now = Date()
        let standardApps = appIndex.snapshot()
        let discoveredApps = fileSearch.cachedDiscoveredApps()

        if term.isEmpty {
            // Keep launcher minimal until the user actually types a query
            return []
        }

        var scored: [(item: LauncherResultKind, score: Int)] = []
        scored.reserveCapacity(16)
        var seenAppPaths = Set<String>()

        func scoreApp(_ app: IndexedApp) {
            if case .application = app.kind {
                guard seenAppPaths.insert(app.path).inserted else { return }
            }
            if let s = FuzzyMatcher.bestScore(query: term, candidates: app.searchCandidates) {
                let kindBonus: Int
                let pathPenalty: Int
                switch app.kind {
                case .application:
                    kindBonus = 120
                    pathPenalty = SpotlightQueryHelper.appPathPenalty(forPath: app.path)
                case .systemSetting:
                    kindBonus = 0
                    pathPenalty = 0
                }
                let total = s + kindBonus + pathPenalty + frecency.bonus(for: app.id, query: term, now: now)
                scored.append((.app(app), total))
            }
        }

        for app in standardApps {
            scoreApp(app)
        }
        for app in discoveredApps {
            scoreApp(app)
        }

        for cmd in Self.builtInCommands {
            let candidates = [cmd.title] + cmd.keywords
            if let s = FuzzyMatcher.bestScore(query: term, candidates: candidates) {
                let total = s + 60 + frecency.bonus(for: cmd.id, query: term, now: now)
                scored.append((.command(cmd), total))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }

        return scored.map(\.item)
    }

    private var pendingReturn: Bool?
    private var validating = false
    private var searchGeneration = 0
    private var validation: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var validationID = 0

    deinit {
        validation?.cancel()
        activation?.cancel()
        watchers.forEach { $0.cancel() }
    }

    private func cancelValidation(clearResults: Bool = true) {
        pendingReturn = nil
        validating = false
        searchGeneration &+= 1
        validationID &+= 1
        activation?.cancel()
        validation?.cancel()
        validation = nil
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        if clearResults {
            results = []
        }
    }

    private func invalidate(_ path: String) {
        fileSearch.invalidate(path: path)
        lastFileQueryTerm = ""
        cachedFileHits = []
        recomputeResults()
    }

    /// 表示中の項目のみ監視する。Spotlight の途中結果や閉じたパネルには戻さない。
    func validate(_ ranked: [LauncherResultKind]) {
        validation?.cancel()
        validating = true
        validationID &+= 1
        let id = validationID
        let limit = maxVisibleResults
        validation = Task.detached(priority: .userInitiated) { [weak self] in
            var visible: [LauncherResultKind] = []
            var watchedPaths: [String] = []
            for var item in ranked {
                if Task.isCancelled || visible.count >= limit { break }
                if let path = item.filePath {
                    guard !SpotlightQueryHelper.isExcludedSpotlightPath(path) else { continue }
                    if item.isApplication && !LauncherAppDiscovery.isLaunchable(path) { continue }
                    var directory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else {
                        continue
                    }
                    if case .file(var hit) = item {
                        hit.isDirectory = directory.boolValue && !hit.isApplication
                        item = .file(hit)
                    }
                    watchedPaths.append(path)
                }
                visible.append(item)
            }
            await self?.publish(visible, watchedPaths: watchedPaths, id: id)
        }
    }

    private func publish(_ items: [LauncherResultKind], watchedPaths: [String], id: Int) {
        guard !Task.isCancelled, validationID == id else { return }
        watchers.forEach { $0.cancel() }
        watchers.removeAll(keepingCapacity: true)

        // Create and resume O_EVTONLY|O_CLOEXEC watchers on @MainActor only when publishing
        // so cancelled tasks or deallocated view models can never leak open FDs or uncancelled sources.
        var newWatchers: [DispatchSourceFileSystemObject] = []
        newWatchers.reserveCapacity(watchedPaths.count)
        for path in watchedPaths {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.validationID == id else { return }
                    self.invalidate(path)
                }
            }
            source.resume()
            newWatchers.append(source)
        }
        watchers = newWatchers
        results = items
        validating = false
        clampSelection()
        if let alternate = pendingReturn {
            pendingReturn = nil
            activateSelected(alternate: alternate)
        }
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
