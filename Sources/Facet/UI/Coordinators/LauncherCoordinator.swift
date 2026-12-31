import FacetCore
import Foundation

/// ランチャー本体と、その索引・クリップボード監視・グローバルホットキーの同期。
@MainActor
final class LauncherCoordinator {
    let stats = LauncherSettingsStore()
    let clipboardMonitor: ClipboardMonitor
    let frecency: FrecencyStore
    let controller: LauncherPanelController

    var config: () -> LauncherConfig = { LauncherConfig() }
    var isPaused: () -> Bool = { false }
    var onOpenSettings: (() -> Void)?
    var onOpenNotesBoard: (() -> Void)?
    var onSaveQuickNote: ((String, NoteColor) -> Bool)?

    private let isStaging: Bool
    private let inputEngine: InputEngine
    private let appIndex = AppIndexService()
    private let spotlight = SpotlightFileSearch()
    private let hotKeys = GlobalHotKeyRegistrar()

    var viewModel: LauncherViewModel { controller.viewModel }

    init(environment: AppEnvironment, config loaded: AppConfig, inputEngine: InputEngine, actions: SystemActions) {
        isStaging = environment.isStaging
        self.inputEngine = inputEngine
        clipboardMonitor = ClipboardMonitor(maxItems: loaded.launcher.clipboardMaxItems, url: environment.clipboardHistoryURL)
        frecency = FrecencyStore(url: environment.frecencyURL)
        stats.clipboardHistoryCount = clipboardMonitor.store.entries.count

        let viewModel = LauncherViewModel(
            appIndex: appIndex,
            fileSearch: spotlight,
            clipboardMonitor: clipboardMonitor,
            frecency: frecency,
            maxVisibleResults: loaded.launcher.maxVisibleResults,
            windowScale: loaded.launcher.uiScale,
            widthScale: loaded.launcher.widthScale,
            backdropOpacity: loaded.launcher.backdropOpacity,
            terminalWidth: loaded.launcher.terminalWidth,
            terminalHeight: loaded.launcher.terminalHeight,
            quickNotePrefixes: loaded.notes.quickNotePrefixes
        )
        // コントローラーの依存は `self` の完成後に差し込まれるため、呼び出し時に参照する。
        weak var weakSelf: LauncherCoordinator?
        controller = LauncherPanelController(
            viewModel: viewModel,
            actions: actions,
            getConfig: { weakSelf?.config() ?? LauncherConfig() },
            onOpenFacetSettings: { weakSelf?.onOpenSettings?() },
            onSaveQuickNote: { body, color in weakSelf?.onSaveQuickNote?(body, color) ?? false },
            onOpenNotesBoard: { weakSelf?.onOpenNotesBoard?() }
        )
        weakSelf = self

        appIndex.onIndexUpdated = { [weak self] count in
            guard let self else { return }
            if stats.indexedAppCount != count {
                stats.indexedAppCount = count
            }
            refreshVisibleResults(in: .all)
        }
        clipboardMonitor.onChanged = { [weak self] in
            guard let self else { return }
            let count = clipboardMonitor.store.entries.count
            if stats.clipboardHistoryCount != count {
                stats.clipboardHistoryCount = count
            }
            refreshVisibleResults(in: .clipboard)
        }
        inputEngine.onLauncherHotKey = { [weak self] in self?.toggle(mode: .all) }
        inputEngine.onClipboardHotKey = { [weak self] in self?.toggle(mode: .clipboard) }
        inputEngine.onPotentialCopy = { [weak self] in self?.clipboardMonitor.notifyPotentialCopy() }
        hotKeys.onLauncherHotKey = { [weak self] in self?.toggle(mode: .all) }
        hotKeys.onClipboardHotKey = { [weak self] in self?.toggle(mode: .clipboard) }
    }

    private func refreshVisibleResults(in mode: LauncherSearchMode) {
        if controller.isVisible && viewModel.effectiveMode == mode {
            viewModel.recomputeResults()
        }
    }

    func start() {
        let cfg = config()
        appIndex.start(includeSystemSettings: cfg.includeSystemSettings)
        clipboardMonitor.start(enabled: cfg.enabled && cfg.clipboardEnabled, maxItems: cfg.clipboardMaxItems)
        syncHotKeys()
    }

    func suspend() {
        hotKeys.unregisterAll()
        clipboardMonitor.setAsleep(true)
        frecency.flush()
    }

    func resume() {
        if isStaging { syncHotKeys() }
        clipboardMonitor.setAsleep(false)
    }

    func stop() {
        hotKeys.unregisterAll()
        spotlight.cancel()
        appIndex.stop()
        clipboardMonitor.stop()
        frecency.flush()
    }

    func toggle(mode: LauncherSearchMode) {
        controller.toggle(mode: mode)
    }

    func apply(_ cfg: LauncherConfig, from oldCfg: LauncherConfig?) {
        viewModel.maxVisibleResults = max(3, min(12, cfg.maxVisibleResults))
        viewModel.windowScale = max(0.75, min(1.4, cfg.uiScale))
        viewModel.widthScale = max(0.7, min(1.5, cfg.widthScale))
        viewModel.backdropOpacity = max(0.0, min(0.85, cfg.backdropOpacity))
        viewModel.terminalWidth = max(540, min(1440, cfg.terminalWidth))
        viewModel.terminalHeight = max(320, min(960, cfg.terminalHeight))
        if oldCfg?.terminalWidth != cfg.terminalWidth || oldCfg?.terminalHeight != cfg.terminalHeight {
            controller.updateTerminalDimensionsIfVisible()
        }

        if oldCfg == nil || oldCfg?.includeSystemSettings != cfg.includeSystemSettings {
            appIndex.update(includeSystemSettings: cfg.includeSystemSettings)
        }
        if oldCfg == nil
            || oldCfg?.enabled != cfg.enabled
            || oldCfg?.clipboardEnabled != cfg.clipboardEnabled
            || oldCfg?.clipboardMaxItems != cfg.clipboardMaxItems {
            clipboardMonitor.update(enabled: cfg.enabled && cfg.clipboardEnabled, maxItems: cfg.clipboardMaxItems)
        }
        if oldCfg == nil
            || oldCfg?.enabled != cfg.enabled
            || oldCfg?.hotkey != cfg.hotkey
            || oldCfg?.clipboardEnabled != cfg.clipboardEnabled
            || oldCfg?.clipboardHotkey != cfg.clipboardHotkey {
            syncHotKeys()
        }
        if oldCfg == nil || oldCfg?.enabled != cfg.enabled || oldCfg?.hotkey != cfg.hotkey {
            refreshHotKeyConflicts()
        }
    }

    func syncHotKeys() {
        guard !isPaused() else { return }
        // Production uses InputEngine's existing CGEventTap (zero extra listeners).
        // Staging (or when Accessibility is not yet granted) uses zero-polling Carbon RegisterEventHotKey.
        let useCarbonFallback = isStaging || !inputEngine.isTapActive
        let cfg = config()
        if useCarbonFallback && cfg.enabled {
            hotKeys.configure(launcher: cfg)
        } else {
            hotKeys.unregisterAll()
        }
    }

    func refreshHotKeyConflicts() {
        let cfg = config()
        let next = cfg.enabled ? ShortcutConflictDetector.conflicts(for: cfg.hotkey) : []
        if stats.hotkeyConflicts != next {
            stats.hotkeyConflicts = next
        }
    }
}
