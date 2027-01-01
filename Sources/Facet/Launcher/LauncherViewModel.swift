import AppKit
import Foundation
import SwiftUI
import FacetCore

@MainActor
final class LauncherViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet {
            if query != oldValue && !isBatchUpdating {
                if !isApplyingCompletion && !terminalCompletions.isEmpty {
                    clearTerminalCompletions()
                }
                // 前の検索語で動かした選択位置を残すと、Return で意図しない候補が起動する。
                selectedIndex = 0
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

    var cachedFileHits: [SpotlightFileHit] = []
    var lastFileQueryTerm: String = ""
    var isBatchUpdating: Bool = false
    var isTerminalSessionActive: Bool = false
    var terminalHistoryIndex: Int?
    var terminalDraftBeforeHistory: String = ""
    var isApplyingCompletion: Bool = false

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
        validator.onPathInvalidated = { [weak self] path in
            self?.invalidate(path)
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
        if validator.isValidating {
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

    func icon(for item: LauncherResultKind) -> NSImage? {
        switch item {
        case .app(let app):
            return appIndex.icon(forPath: app.path)
        case .file(let hit):
            return appIndex.icon(forPath: hit.path)
        case .clipboard(let entry):
            guard let bid = entry.sourceBundleID else { return nil }
            return appIndex.icon(forBundleID: bid)
        case .command:
            return nil
        }
    }

    private var pendingReturn: Bool?
    var searchGeneration = 0
    private var activation: Task<Void, Never>?
    private let validator = LauncherResultValidator()

    deinit {
        activation?.cancel()
    }

    func cancelValidation(clearResults: Bool = true) {
        pendingReturn = nil
        searchGeneration &+= 1
        activation?.cancel()
        validator.cancel()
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
        validator.validate(ranked, limit: maxVisibleResults) { [weak self] visible in
            guard let self else { return }
            publishKeepingSelection(visible)
            if let alternate = pendingReturn {
                pendingReturn = nil
                activateSelected(alternate: alternate)
            }
        }
    }

    /// 遅れて届いた結果で順位が変わっても、矢印キーで選んだ項目から選択を移さない。
    private func publishKeepingSelection(_ visible: [LauncherResultKind]) {
        let chosen = selectedIndex > 0 ? selectedResult?.id : nil
        results = visible
        if let chosen, let index = visible.firstIndex(where: { $0.id == chosen }) {
            selectedIndex = index
        } else {
            clampSelection()
        }
    }

    func clampSelection() {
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
