import SwiftUI
import AppKit
import Combine
import ServiceManagement
import FacetCore
import MonitorCore
import AntiSleepCore

@MainActor
final class AppState: ObservableObject {
    private static let watchedConflictingApps: [(bundleID: String, label: String)] = [
        ("local.codex.MenuDrawer", "MenuDrawer"),
        ("com.hegenberg.BetterTouchTool", "BetterTouchTool"),
        ("com.lujjjh.LinearMouse", "LinearMouse")
    ]

    @Published var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            scheduleConfigSave()
            if config.notes.detailUIScale != oldValue.notes.detailUIScale {
                notesBoardWindowController?.updateDetailUIScale(config.notes.detailUIScale)
            }
            if config.notes.bodyFontSizePx != oldValue.notes.bodyFontSizePx {
                notesBoardWindowController?.updateBodyFontSizePx(config.notes.bodyFontSizePx)
            }
            if config.notes.quickNotePrefixes != oldValue.notes.quickNotePrefixes {
                launcherController?.viewModel.quickNotePrefixes = config.notes.quickNotePrefixes
                notesBoardWindowController?.updateQuickNotePrefixes(config.notes.quickNotePrefixes)
            }
            onConfigChanged?(oldValue, config)
        }
    }
    @Published var selectedTab: SettingsTab = .dashboard {
        didSet {
            updateSamplingCadence()
            updateForceTouchLiveGate()
            if (selectedTab == .performance || selectedTab == .battery) && isSettingsWindowVisible {
                sampleOnce()
                refreshHeavyDashboardData(forcePowerlog: false)
            } else if selectedTab == .menuBar && isSettingsWindowVisible {
                refreshDrawerList()
            }
        }
    }
    @Published var antiSleepState: ProtectionSwitchState = ProtectionSwitchState(enabled: false, protection: nil)
    @Published var accessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published var tapActive: Bool = false
    @Published var multitouchDevices: Int32 = 0
    @Published var helperAvailable: Bool = false

    @Published var conflictingApps: [String] = []

    @Published var capturingRuleID: UUID?
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    /// Isolated observable stores so 2s telemetry ticks, 60Hz trackpad updates, and clipboard copies
    /// never invalidate unrelated settings panes.
    let telemetry = LiveTelemetryStore()
    let analytics = PowerAnalyticsStore()
    let trackpad = TrackpadTelemetryStore()
    let drawer = DrawerStore()
    let launcherStats = LauncherSettingsStore()

    /// Environment holding staging flag, isolated UserDefaults suite, and storage paths.
    let environment: AppEnvironment
    var isStaging: Bool { environment.isStaging }
    private var configDefaults: UserDefaults { environment.defaults }

    let batteryHistory: BatteryHistory
    let storageEngine: StorageEngine
    let actions = SystemActions()
    let inputEngine: InputEngine
    let forceTouchMonitor: ForceTouchMonitor
    let appIndexService = AppIndexService()
    let spotlightFileSearch = SpotlightFileSearch()
    let clipboardMonitor: ClipboardMonitor
    let launcherFrecency: FrecencyStore
    let globalHotKeyRegistrar = GlobalHotKeyRegistrar()
    let noteStore: NoteStore
    private(set) var floatingNotesController: FloatingNoteWindowController!
    private(set) var notesBoardWindowController: NotesBoardWindowController!
    private(set) var launcherController: LauncherPanelController!

    private nonisolated let sampler = Sampler()
    private let samplerQueue = DispatchQueue(label: "facet.monitor.sampler", qos: .utility)
    private let sleepDiagQueue = DispatchQueue(label: "facet.monitor.sleepDiag", qos: .background)
    private let powerQueue = DispatchQueue(label: "facet.power.serial", qos: .utility)
    private nonisolated let systemPower = SystemPower()
    private nonisolated let protectionSwitch: ProtectionSwitch
    private let clamshellMonitor = ClamshellMonitor()
    private var monitorTimer: Timer?
    private var monitorInterval: TimeInterval = 0
    private var powerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var drawerReconcileTask: Task<Void, Never>?
    private var drawerRefreshTask: Task<Void, Never>?
    private var isSettingsWindowVisible = false
    private var isPopoverVisible = false
    private var servicePolicy = ServicePolicy()
    private var wakeRefresh: Task<Void, Never>?
    private var needsBackfill = false
    private var servicesRunning = false
    private var lastPowerlogFetch: Date = .distantPast
    private var lastTopMemFetch: Date = .distantPast
    private var lastHelperCheckDate: Date = .distantPast
    private var cachedLastCharged: (date: Date, percent: Int)?
    private var powerlogScreenOnMap: [Int: Double] = [:] // hourKey -> minutes
    private var liveScreenOnMap: [Int: Double] = [:]     // hourKey -> minutes
    private var lastScreenOnTick: Date?
    private var sampleTickCounter: Int = 0
    private final class AppDisplayCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: (name: String, path: String?)] = [:]

        func get(_ bundleID: String) -> (name: String, path: String?)? {
            lock.lock()
            defer { lock.unlock() }
            return cache[bundleID]
        }

        func set(_ bundleID: String, value: (name: String, path: String?)) {
            lock.lock()
            if cache.count >= 256 {
                cache.removeAll()
            }
            cache[bundleID] = value
            lock.unlock()
        }
    }

    private var pendingConfigSave: DispatchWorkItem?
    private nonisolated static let appDisplayCache = AppDisplayCache()

    var onConfigChanged: ((AppConfig, AppConfig) -> Void)?
    var onStatusVisualsChanged: (() -> Void)?
    var onRequestOpenSettings: ((SettingsTab?) -> Void)?

    private func scheduleConfigSave() {
        pendingConfigSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingConfigSave = nil
            ConfigStore.save(self.config, to: self.configDefaults)
        }
        pendingConfigSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func flushConfig() {
        guard let work = pendingConfigSave else { return }
        work.cancel()
        pendingConfigSave = nil
        ConfigStore.save(config, to: configDefaults)
    }

    init(environment: AppEnvironment = .current()) {
        self.environment = environment
        let staging = environment.isStaging

        let loaded = environment.loadInitialConfig()
        self.config = loaded

        self.batteryHistory = BatteryHistory(url: environment.batteryHistoryURL)
        self.telemetry.refreshFilledBatteryBuckets(from: self.batteryHistory.samples, now: Date(), force: true)
        self.storageEngine = StorageEngine(defaults: environment.defaults)
        self.clipboardMonitor = ClipboardMonitor(
            maxItems: loaded.launcher.clipboardMaxItems,
            url: environment.clipboardHistoryURL
        )
        self.launcherFrecency = FrecencyStore(url: environment.frecencyURL)
        self.launcherStats.clipboardHistoryCount = self.clipboardMonitor.store.entries.count

        let powerRef = self.systemPower
        self.protectionSwitch = ProtectionSwitch { ProtectionSession(backend: powerRef) }

        self.inputEngine = InputEngine(config: loaded, actions: self.actions)
        let actionsRef = self.actions
        self.forceTouchMonitor = ForceTouchMonitor(config: loaded.forceTouch) { action in
            if !staging {
                actionsRef.perform(action)
            }
        }

        self.noteStore = NoteStore(fileURL: environment.notesFileURL)
        self.actions.onToggleAntiSleep = { [weak self] in
            self?.toggleAntiSleep()
        }
        self.storageEngine.ownIconIsHidden = { [weak self] in
            self?.config.menuBarMode == .hidden
        }
        self.storageEngine.mover.onMovingChanged = { [weak self] moving in
            self?.inputEngine.setBypassForDrawer(moving)
        }
        self.storageEngine.onChange = { [weak self] in
            self?.refreshDrawerList()
            self?.onStatusVisualsChanged?()
        }
        self.forceTouchMonitor.onLiveTelemetry = { [weak self] fingers, stage, pressure in
            self?.trackpad.update(fingers: fingers, stage: stage, pressure: pressure)
        }
        self.analytics.onEnergyWindowChanged = { [weak self] _ in
            self?.refreshPowerlogData(includeBatteryBackfill: false)
        }

        let launcherVM = LauncherViewModel(
            appIndex: self.appIndexService,
            fileSearch: self.spotlightFileSearch,
            clipboardMonitor: self.clipboardMonitor,
            frecency: self.launcherFrecency,
            maxVisibleResults: loaded.launcher.maxVisibleResults,
            windowScale: loaded.launcher.uiScale,
            widthScale: loaded.launcher.widthScale,
            backdropOpacity: loaded.launcher.backdropOpacity,
            terminalWidth: loaded.launcher.terminalWidth,
            terminalHeight: loaded.launcher.terminalHeight,
            quickNotePrefixes: loaded.notes.quickNotePrefixes
        )
        self.launcherController = LauncherPanelController(
            viewModel: launcherVM,
            actions: self.actions,
            getConfig: { [weak self] in self?.config.launcher ?? LauncherConfig() },
            onOpenFacetSettings: { [weak self] in self?.onRequestOpenSettings?(.launcher) },
            onSaveQuickNote: { [weak self] rawBody, color in
                guard let self, !self.noteStore.readBlocked else { return false }
                let parsed = NoteTagParser.parseQuickNote(rawBody)
                self.noteStore.createNote(
                    title: "",
                    body: parsed.body,
                    color: color,
                    labels: parsed.tags,
                    isFloating: false
                )
                return true
            },
            onOpenNotesBoard: { [weak self] in self?.openNotesBoard() }
        )
        self.floatingNotesController = FloatingNoteWindowController(
            store: self.noteStore,
            onOpenBoard: { [weak self] in self?.openNotesBoard() }
        )
        self.notesBoardWindowController = NotesBoardWindowController(
            store: self.noteStore,
            defaults: environment.defaults,
            frameAutosaveName: environment.notesBoardWindowAutosaveName,
            initialDetailUIScale: loaded.notes.detailUIScale,
            initialBodyFontSizePx: loaded.notes.bodyFontSizePx,
            initialQuickNotePrefixes: loaded.notes.quickNotePrefixes,
            onScaleChange: { [weak self] scale in self?.config.notes.detailUIScale = scale },
            onOpenSettings: { [weak self] in self?.onRequestOpenSettings?(.notes) }
        )

        self.appIndexService.onIndexUpdated = { [weak self] count in
            guard let self else { return }
            self.launcherController.viewModel.clearAppIconLookupCache()
            if self.launcherStats.indexedAppCount != count {
                self.launcherStats.indexedAppCount = count
            }
            if self.launcherController.isVisible && self.launcherController.viewModel.effectiveMode == .all {
                self.launcherController.viewModel.recomputeResults()
            }
        }
        self.clipboardMonitor.onChanged = { [weak self] in
            guard let self else { return }
            let count = self.clipboardMonitor.store.entries.count
            if self.launcherStats.clipboardHistoryCount != count {
                self.launcherStats.clipboardHistoryCount = count
            }
            if self.launcherController.isVisible && self.launcherController.viewModel.effectiveMode == .clipboard {
                self.launcherController.viewModel.recomputeResults()
            }
        }
        self.inputEngine.onLauncherHotKey = { [weak self] in
            self?.toggleLauncher(mode: .all)
        }
        self.inputEngine.onClipboardHotKey = { [weak self] in
            self?.toggleLauncher(mode: .clipboard)
        }
        self.inputEngine.onPotentialCopy = { [weak self] in
            self?.clipboardMonitor.notifyPotentialCopy()
        }
        self.globalHotKeyRegistrar.onLauncherHotKey = { [weak self] in
            self?.toggleLauncher(mode: .all)
        }
        self.globalHotKeyRegistrar.onClipboardHotKey = { [weak self] in
            self?.toggleLauncher(mode: .clipboard)
        }
    }

    func startServices() {
        guard !servicesRunning else { return }
        servicesRunning = true
        refreshPermissionsAndEngines()
        forceTouchMonitor.start()
        multitouchDevices = forceTouchMonitor.attachedDeviceCount
        floatingNotesController.start()
        appIndexService.start(includeSystemSettings: config.launcher.includeSystemSettings)
        clipboardMonitor.start(
            enabled: config.launcher.enabled && config.launcher.clipboardEnabled,
            maxItems: config.launcher.clipboardMaxItems
        )
        syncLauncherHotKeys()

        // Initial sample + Powerlog backfill for pre-launch 24h battery history & per-app energy
        sampleOnce()
        refreshPowerlogData(includeBatteryBackfill: true)
        updateSamplingCadence()

        let events: [(Notification.Name, ServicePolicy.Event)] = [
            (NSWorkspace.screensDidSleepNotification, .screenOff),
            (NSWorkspace.screensDidWakeNotification, .screenOn),
            (NSWorkspace.willSleepNotification, .sleeping),
            (NSWorkspace.didWakeNotification, .awake)
        ]
        for (name, event) in events {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handlePowerEvent(event) }
            })
        }

        // In staging preview mode, skip system-wide power assertions & MenuDrawer auto-reconcile
        // so it runs cleanly side-by-side with production /Applications/Facet.app!
        if isStaging {
            refreshConflicts()
            return
        }

        // Start AntiSleep protection only if configured; powerTimer runs on demand while active.
        if config.antiSleepOnLaunch {
            setAntiSleepEnabled(true)
        }

        // Debounced reconcile on app launch/quit and display changes; skips expensive StatusWindows AX IPC
        // when no drawer icons are stored/saved and the Menu Bar settings pane is not open.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleDrawerReconcile(delayNanoseconds: 1_000_000_000)
                    }
                }
            )
        }
        workspaceObservers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleDrawerReconcile(delayNanoseconds: 300_000_000)
                }
            }
        )

        refreshConflicts()
        if storageEngine.hasStoredOrSavedItems {
            scheduleDrawerReconcile(delayNanoseconds: 800_000_000)
        }
    }

    private func scheduleDrawerReconcile(delayNanoseconds: UInt64) {
        drawerReconcileTask?.cancel()
        drawerReconcileTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                do { try await Task.sleep(nanoseconds: delayNanoseconds) } catch { return }
            }
            guard let self, self.servicesRunning, !self.servicePolicy.paused else { return }
            self.refreshConflicts()
            let needsReconcile = self.storageEngine.hasStoredOrSavedItems
            let needsUIList = self.isSettingsWindowVisible && (self.selectedTab == .menuBar || self.selectedTab == .dashboard)
            if needsReconcile && !self.conflictingApps.contains("MenuDrawer") {
                try? await self.storageEngine.reconcile()
            }
            if needsUIList || needsReconcile {
                self.refreshDrawerList()
            }
        }
    }

    private func handlePowerEvent(_ event: ServicePolicy.Event) {
        guard servicesRunning else { return }
        if event == .sleeping { needsBackfill = true }
        switch servicePolicy.handle(event) {
        case .unchanged: return
        case .pause:
            wakeRefresh?.cancel()
            updateSamplingCadence()
            forceTouchMonitor.pauseForSleep()
            inputEngine.suspendTaps()
            globalHotKeyRegistrar.unregisterAll()
            clipboardMonitor.setAsleep(true)
            launcherFrecency.flush()
            batteryHistory.flush()
            noteStore.flush()
            flushConfig()
        case .resume:
            refreshPermissionsAndEngines()
            if isStaging { syncLauncherHotKeys() }
            forceTouchMonitor.resumeFromSleep()
            multitouchDevices = forceTouchMonitor.attachedDeviceCount
            clipboardMonitor.setAsleep(false)
            updateSamplingCadence()
            sampleOnce()
            if needsBackfill {
                wakeRefresh = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    guard let self, servicesRunning, !servicePolicy.paused else { return }
                    needsBackfill = false
                    refreshPowerlogData(includeBatteryBackfill: true)
                }
            }
        }
    }

    func shutdownServices() async {
        servicesRunning = false
        wakeRefresh?.cancel()
        drawerReconcileTask?.cancel()
        drawerRefreshTask?.cancel()
        monitorTimer?.invalidate()
        monitorTimer = nil
        powerTimer?.invalidate()
        powerTimer = nil
        clamshellMonitor.stop()
        flushConfig()
        batteryHistory.flush()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        forceTouchMonitor.stop()
        globalHotKeyRegistrar.unregisterAll()
        spotlightFileSearch.cancel()
        appIndexService.stop()
        clipboardMonitor.stop()
        launcherFrecency.flush()
        noteStore.flush()
        if isStaging {
            return
        }
        inputEngine.stop()
        try? await storageEngine.restoreAll(keepSelection: true)
        await withCheckedContinuation { cont in
            powerQueue.async { [weak self] in
                _ = self?.protectionSwitch.shutdown()
                cont.resume()
            }
        }
    }

    func refreshConflicts() {
        var found: [String] = []
        for entry in Self.watchedConflictingApps {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID).isEmpty {
                found.append(entry.label)
            }
        }
        conflictingApps = found
        refreshLauncherHotkeyConflicts()
    }

    func refreshLauncherHotkeyConflicts() {
        let next = config.launcher.enabled
            ? ShortcutConflictDetector.conflicts(for: config.launcher.hotkey)
            : []
        if launcherStats.hotkeyConflicts != next {
            launcherStats.hotkeyConflicts = next
        }
    }

    func terminateConflictingApps() {
        for entry in Self.watchedConflictingApps {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID) {
                app.terminate()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshConflicts()
            self?.refreshDrawerList()
        }
    }

    func refreshPermissionsAndEngines() {
        let trusted = AXIsProcessTrusted()
        refreshHelperAvailabilityAsync(force: false)
        applyAccessibilityTrust(trusted)
    }

    private func refreshHelperAvailabilityAsync(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastHelperCheckDate) >= 60.0 else { return }
        lastHelperCheckDate = now
        powerQueue.async { [weak self] in
            let available = PowerHelper.availablePath(force: force) != nil
            DispatchQueue.main.async {
                self?.helperAvailable = available
            }
        }
    }

    private func refreshPermissionsIfNeeded() {
        let trusted = AXIsProcessTrusted()
        guard trusted != accessibilityTrusted || (trusted && !tapActive) else { return }
        applyAccessibilityTrust(trusted)
    }

    private func applyAccessibilityTrust(_ trusted: Bool) {
        guard !servicePolicy.paused else { return }
        accessibilityTrusted = trusted
        if isStaging {
            tapActive = trusted
            clipboardMonitor.setHasTapCopyDetector(false)
            return
        }
        tapActive = trusted ? inputEngine.start() : false
        if tapActive {
            inputEngine.resumeTaps()
            forceTouchMonitor.refreshPermissionsIfNeeded()
        }
        clipboardMonitor.setHasTapCopyDetector(tapActive)
        syncLauncherHotKeys()
    }

    func promptAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Monitoring & Energy-Saving Cadence

    func setSettingsWindowVisible(_ visible: Bool) {
        guard isSettingsWindowVisible != visible else { return }
        isSettingsWindowVisible = visible
        updateSamplingCadence()
        updateForceTouchLiveGate()
        if visible {
            telemetry.notifyVisibleSync()
            if selectedTab == .performance || selectedTab == .battery {
                sampleOnce()
                refreshHeavyDashboardData(forcePowerlog: Date().timeIntervalSince(lastPowerlogFetch) > 45)
            } else if selectedTab == .menuBar || selectedTab == .dashboard {
                refreshDrawerList()
            }
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        updateSamplingCadence()
        if visible {
            sampleOnce()
            if Date().timeIntervalSince(lastPowerlogFetch) > 120 {
                refreshPowerlogData(includeBatteryBackfill: true)
            }
        }
    }

    func updateSamplingCadence() {
        guard let cadence = servicePolicy.cadence(
            live: (isSettingsWindowVisible && selectedTab == .performance) || isPopoverVisible,
            expanded: config.menuBarMode == .expanded,
            battery: isSettingsWindowVisible && selectedTab == .battery
        ) else {
            monitorTimer?.invalidate()
            monitorTimer = nil
            monitorInterval = 0
            return
        }
        let desired = cadence.seconds
        guard abs(desired - monitorInterval) > 0.1 || monitorTimer == nil else { return }

        monitorTimer?.invalidate()
        monitorInterval = desired
        let timer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onMonitorTick()
            }
        }
        // Allow macOS timer coalescing to save significant wakeups & energy
        timer.tolerance = cadence.tolerance
        monitorTimer = timer
    }

    private func updatePowerTimer() {
        guard !isStaging && antiSleepState.enabled else {
            powerTimer?.invalidate()
            powerTimer = nil
            clamshellMonitor.stop()
            return
        }
        if powerTimer == nil {
            // IORegistry reads + ClamshellMonitor handle lid transitions immediately;
            // keep only a relaxed 30s safety check to self-heal external pmset changes.
            let timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.reconcileAntiSleep()
                }
            }
            timer.tolerance = 10.0
            powerTimer = timer
        }
        clamshellMonitor.start { [weak self] _ in
            self?.reconcileAntiSleep()
        }
    }

    private func updateForceTouchLiveGate() {
        let active = isSettingsWindowVisible && selectedTab == .keys
        forceTouchMonitor.setLiveTelemetryActive(active)
    }

    private func onMonitorTick() {
        guard !servicePolicy.paused else { return }
        sampleTickCounter += 1
        // Avoid polling TCC every tick once Accessibility permission is granted and tap is active.
        if !accessibilityTrusted || !tapActive {
            refreshPermissionsIfNeeded()
        }

        let needsLiveMetrics = isSettingsWindowVisible || isPopoverVisible || config.menuBarMode == .expanded
        if !needsLiveMetrics {
            // In pure background idle (5-min cadence), skip unused CPU/GPU/Memory IOKit reads
            // and record only the battery level for continuous 24h history.
            sampleBatteryOnly()
            return
        }

        let needsBattery = isSettingsWindowVisible || isPopoverVisible || (sampleTickCounter % 12 == 0)
        sampleOnce(includeBattery: needsBattery)

        if isSettingsWindowVisible && (selectedTab == .performance || selectedTab == .battery) {
            if selectedTab == .performance && Date().timeIntervalSince(lastTopMemFetch) >= 4.0 {
                refreshTopMemoryProcesses()
            }
            if Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
                refreshPowerlogData(includeBatteryBackfill: true)
            }
        }
    }

    /// Lightweight background-only battery sample (no CPU/GPU/Memory/IOAccelerator reads).
    private func sampleBatteryOnly() {
        guard !servicePolicy.paused else { return }
        samplerQueue.async { [weak self] in
            guard let self, let b = Sampler.battery() else { return }
            let now = Date()
            DispatchQueue.main.async {
                self.telemetry.updateBatteryOnly(b, date: now, publishToSwiftUI: self.isSettingsWindowVisible)
                self.batteryHistory.record(BatterySample(date: now, level: b.level, charging: b.charging, isSleep: false))
                self.telemetry.refreshFilledBatteryBuckets(
                    from: self.batteryHistory.samples,
                    now: now,
                    publishToSwiftUI: self.isSettingsWindowVisible
                )
            }
        }
    }

    func refreshHeavyDashboardData(forcePowerlog: Bool) {
        guard !servicePolicy.paused else { return }
        refreshTopMemoryProcesses()
        refreshSleepPreventers()
        if forcePowerlog || analytics.appEnergyItems.isEmpty || Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
            refreshPowerlogData(includeBatteryBackfill: true)
        }
    }

    /// `pmset -g assertions` is cheap, so actionable sleep preventers ride the regular refresh.
    private func refreshSleepPreventers() {
        sleepDiagQueue.async { [weak self] in
            let preventers = SleepDiagnostics.readActionablePreventers()
            DispatchQueue.main.async {
                self?.analytics.sleepPreventers = preventers
            }
        }
    }

    /// `pmset -g log` is tens of MB, so run it on a dedicated background queue that never blocks 2s live sampling.
    func runSleepDiagnosis() {
        guard !analytics.sleepDiagnosisRunning else { return }
        analytics.sleepDiagnosisRunning = true
        sleepDiagQueue.async { [weak self] in
            let summary = SleepDiagnostics.readLogSummary(now: Date(), hours: 7 * 24)
            DispatchQueue.main.async {
                guard let self else { return }
                self.analytics.sleepDiagnosis = summary
                self.analytics.sleepDiagnosisRunning = false
            }
        }
    }

    private func sampleOnce(includeBattery: Bool = true) {
        guard !servicePolicy.paused else { return }
        let shouldNotifyVisuals = isPopoverVisible || config.menuBarMode == .expanded
        samplerQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.sampler.sample(includeBattery: includeBattery)
            DispatchQueue.main.async {
                var merged = snap
                if !includeBattery {
                    merged.battery = self.telemetry.snapshot.battery
                }
                let publishUI = self.isSettingsWindowVisible
                let appendHist = publishUI && self.selectedTab == .performance
                self.telemetry.applySample(merged, appendHistories: appendHist, publishToSwiftUI: publishUI)
                self.trackLiveScreenOn(now: merged.date, publishToSwiftUI: publishUI)
                if includeBattery, let b = merged.battery {
                    self.batteryHistory.record(BatterySample(date: merged.date, level: b.level, charging: b.charging, isSleep: false))
                    self.telemetry.refreshFilledBatteryBuckets(
                        from: self.batteryHistory.samples,
                        now: merged.date,
                        publishToSwiftUI: publishUI
                    )
                }
                if shouldNotifyVisuals {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    /// Lightweight live screen-on accumulator so the current (WAL-unflushed) hour bar updates smoothly in real time.
    private func trackLiveScreenOn(now: Date, publishToSwiftUI: Bool) {
        defer { lastScreenOnTick = now }
        guard let prev = lastScreenOnTick else { return }
        let dt = now.timeIntervalSince(prev)
        // Ignore sleep jumps (> 90s gap) or clock glitches
        guard dt > 0, dt <= 90 else { return }
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }

        let hourKey = Int(floor(now.timeIntervalSince1970 / 3600.0))
        let prevMins = liveScreenOnMap[hourKey] ?? 0
        // Estimate elapsed minutes in the current hour conservatively: accumulate actual awake deltas
        let updated = min(60.0, prevMins + dt / 60.0)
        liveScreenOnMap[hourKey] = updated

        // Prune older than 26h
        let minKey = hourKey - 26
        liveScreenOnMap = liveScreenOnMap.filter { $0.key >= minKey }
        rebuildScreenOnHours(now: now, publishToSwiftUI: publishToSwiftUI)
    }

    private func rebuildScreenOnHours(now: Date, publishToSwiftUI: Bool) {
        let curKey = Int(floor(now.timeIntervalSince1970 / 3600.0))
        let minKey = curKey - 25
        var combined: [Int: Double] = [:]
        for (k, v) in powerlogScreenOnMap where k >= minKey && k <= curKey {
            combined[k] = v
        }
        for (k, v) in liveScreenOnMap where k >= minKey && k <= curKey {
            // Take the larger of Powerlog vs live-tracked minutes instead of summing both
            // so hours already flushed to Powerlog are never double-counted.
            let base = combined[k] ?? 0
            combined[k] = min(60.0, max(base, v))
        }
        let buckets = combined
            .sorted { $0.key < $1.key }
            .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
        telemetry.updateScreenOnHours(buckets, publishToSwiftUI: publishToSwiftUI)
    }

    private func refreshTopMemoryProcesses() {
        lastTopMemFetch = Date()
        samplerQueue.async { [weak self] in
            let procs = Sampler.topMemoryProcesses(limit: 4)
            DispatchQueue.main.async {
                guard let self else { return }
                self.telemetry.updateTopMemoryProcesses(procs, publishToSwiftUI: self.isSettingsWindowVisible)
            }
        }
    }

    func refreshPowerlogData(includeBatteryBackfill: Bool) {
        guard !servicePolicy.paused else { return }
        lastPowerlogFetch = Date()
        let hours = analytics.energyWindowHours
        samplerQueue.async { [weak self] in
            let now = Date()
            let pl = PowerlogReader.readDashboardSnapshot(
                includeBatteryBackfill: includeBatteryBackfill,
                energyHours: hours,
                limit: 8,
                now: now
            ) { bundleID in
                Self.resolveAppDisplay(forBundleID: bundleID)
            }

            DispatchQueue.main.async {
                guard let self else { return }
                if let backfill = pl.battery {
                    self.batteryHistory.mergeBackfill(backfill.samples, now: now)
                    self.telemetry.refreshFilledBatteryBuckets(
                        from: self.batteryHistory.samples,
                        now: now,
                        force: true,
                        publishToSwiftUI: self.isSettingsWindowVisible
                    )
                    if let d = backfill.lastChargedDate, let p = backfill.lastChargedPercent {
                        self.cachedLastCharged = (d, p)
                    }
                    self.analytics.batterySummary = BatteryHistory.summarize(
                        self.batteryHistory.samples,
                        lastChargedDate: self.cachedLastCharged?.date,
                        lastChargedPercent: self.cachedLastCharged?.percent,
                        now: now
                    )
                    var map: [Int: Double] = [:]
                    for h in backfill.screenOnHours {
                        let k = Int(floor(h.hourStart.timeIntervalSince1970 / 3600.0))
                        map[k] = h.minutes
                    }
                    self.powerlogScreenOnMap = map
                    self.rebuildScreenOnHours(now: now, publishToSwiftUI: self.isSettingsWindowVisible)
                }
                if let slope = pl.slopeStats {
                    self.analytics.batterySlopeStats = slope
                }
                self.analytics.appEnergyItems = pl.energy.items
                self.analytics.appPowerRates = pl.powerRates
                self.analytics.idleDrainReport = pl.idleReport
                self.analytics.batteryIdleReport = pl.batteryIdleReport
                if self.isPopoverVisible {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    private nonisolated static func resolveAppDisplay(forBundleID bundleID: String) -> (name: String, path: String?) {
        if let cached = appDisplayCache.get(bundleID) {
            return cached
        }

        let resolved: (name: String, path: String?)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            // FileManager.displayName returns the localized Finder/macOS app name without leaking global CFBundle cache.
            let localized = FileManager.default.displayName(atPath: url.path)
            let strippedLocalized = localized.hasSuffix(".app")
                ? String(localized.dropLast(4))
                : localized
            let display: String
            if !strippedLocalized.isEmpty {
                display = strippedLocalized
            } else {
                let plistPath = url.appendingPathComponent("Contents/Info.plist").path
                let plist = FileManager.default.contents(atPath: plistPath)
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
                let cfDisplay = (plist?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let cfName = (plist?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                display = cfDisplay ?? cfName ?? url.deletingPathExtension().lastPathComponent
            }
            resolved = (display, url.path)
        } else {
            // Friendly fallback names for common macOS system services & daemons
            let knownServices: [(match: String, label: String)] = [
                ("Kotoeri", "日本語入力（ことえり）"),
                ("weather.widget", "天気ウィジェット"),
                ("com.openssh.sshd", "SSH (sshd)"),
                ("com.apple.WindowServer", "WindowServer"),
                ("com.apple.audio.coreaudiod", "オーディオ (coreaudiod)"),
                ("com.apple.kernel_task", "macOS カーネル"),
                ("com.apple.Spotlight", "Spotlight 検索"),
                ("com.apple.mdworker", "Spotlight 検索"),
                ("com.apple.corespotlightd", "Spotlight 検索"),
                ("com.apple.airportd", "Wi-Fi 通信"),
                ("DriverKit-AppleBCMWLAN", "Wi-Fi 通信"),
                ("XprotectFramework", "XProtect（セキュリティ）"),
                ("com.apple.mobileassetd", "システムデータ管理（mobileassetd）"),
                ("com.apple.softwareupdated", "ソフトウェアアップデート"),
                ("com.apple.backupd", "Time Machine"),
                ("com.apple.installd", "インストーラ"),
                ("com.apple.dasd", "システムスケジューラ"),
                ("com.apple.opendirectoryd", "OpenDirectory")
            ]
            if let match = knownServices.first(where: { bundleID.contains($0.match) }) {
                resolved = (match.label, nil)
            } else {
                let lastSegment = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
                resolved = (lastSegment, nil)
            }
        }

        appDisplayCache.set(bundleID, value: resolved)
        return resolved
    }

    // MARK: - Anti-Sleep
    func toggleAntiSleep() {
        setAntiSleepEnabled(!antiSleepState.enabled)
    }

    func setAntiSleepEnabled(_ enabled: Bool) {
        if isStaging {
            // Visual simulation only in staging preview so production power assertions are never touched
            let mockProtection = enabled
                ? ProtectionStatus(
                    idleProtected: true,
                    lidProtected: helperAvailable,
                    detail: "プレビュー表示中（本番のスリープ設定には影響しません）"
                )
                : nil
            self.antiSleepState = ProtectionSwitchState(enabled: enabled, protection: mockProtection)
            self.onStatusVisualsChanged?()
            return
        }
        powerQueue.async { [weak self] in
            guard let self else { return }
            let state = self.protectionSwitch.setEnabled(enabled)
            let helperOK = PowerHelper.availablePath(force: false) != nil
            DispatchQueue.main.async {
                self.antiSleepState = state
                self.helperAvailable = helperOK
                self.lastHelperCheckDate = Date()
                self.updatePowerTimer()
                self.onStatusVisualsChanged?()
            }
        }
    }

    private func reconcileAntiSleep() {
        powerQueue.async { [weak self] in
            guard let self else { return }
            guard self.protectionSwitch.enabled else { return }
            let state = self.protectionSwitch.reconcile()
            DispatchQueue.main.async {
                guard state != self.antiSleepState else { return }
                self.antiSleepState = state
                self.onStatusVisualsChanged?()
            }
        }
    }

    // MARK: - MenuDrawer
    func refreshDrawerList() {
        drawerRefreshTask?.cancel()
        drawerRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let icons = await self.storageEngine.itemsAsync()
            guard !Task.isCancelled else { return }
            self.drawer.update(
                icons: icons,
                hiddenIDs: self.storageEngine.selectedIDs,
                isBusy: self.storageEngine.isBusy
            )
        }
    }

    func toggleDrawerIcon(_ icon: MenuIcon) {
        let hide = !storageEngine.selectedIDs.contains(icon.id)
        drawer.statusMessage = nil
        drawer.setBusy(true)
        Task {
            do {
                try await storageEngine.setHidden(icon, hide)
                drawer.statusMessage = hide ? "「\(icon.title)」を収納しました" : "「\(icon.title)」を取り出しました"
            } catch {
                drawer.statusMessage = error.localizedDescription
            }
            refreshDrawerList()
        }
    }

    func restoreAllDrawerIcons() {
        drawer.statusMessage = nil
        drawer.setBusy(true)
        Task {
            do {
                try await storageEngine.restoreAll(keepSelection: false)
                drawer.statusMessage = "すべてのアイコンを取り出しました"
            } catch {
                drawer.statusMessage = error.localizedDescription
            }
            refreshDrawerList()
        }
    }

    private var localCaptureMonitor: Any?

    // MARK: - Key Bindings Helpers
    func startKeyCapture(for ruleID: UUID) {
        cancelKeyCapture()
        capturingRuleID = ruleID
        if isStaging {
            localCaptureMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let code = event.keyCode
                if let idx = self.config.keyBindings.firstIndex(where: { $0.id == ruleID }) {
                    self.config.keyBindings[idx].keyCode = code
                    self.config.keyBindings[idx].keyLabel = AppConfig.keyName(for: code)
                }
                self.cancelKeyCapture()
                return nil
            }
            return
        }
        inputEngine.beginKeyCapture { [weak self] code in
            guard let self else { return }
            if let idx = self.config.keyBindings.firstIndex(where: { $0.id == ruleID }) {
                self.config.keyBindings[idx].keyCode = code
                self.config.keyBindings[idx].keyLabel = AppConfig.keyName(for: code)
            }
            self.capturingRuleID = nil
        }
    }

    func cancelKeyCapture() {
        capturingRuleID = nil
        if let mon = localCaptureMonitor {
            NSEvent.removeMonitor(mon)
            localCaptureMonitor = nil
        }
        inputEngine.cancelKeyCapture()
    }

    func pickApplication(for ruleID: UUID) {
        let panel = NSOpenPanel()
        panel.title = "起動するアプリケーションを選択"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let idx = config.keyBindings.firstIndex(where: { $0.id == ruleID }) {
            let toggleHide: Bool
            if case .launchApp(_, let th) = config.keyBindings[idx].action { toggleHide = th } else { toggleHide = false }
            config.keyBindings[idx].action = .launchApp(path: url.path, toggleHide: toggleHide)
        }
    }

    @discardableResult
    func addNewKeyRule() -> KeyBindingRule {
        let newRule = KeyBindingRule(keyCode: 96, keyLabel: "F5", action: .toggleAppearance)
        config.keyBindings.append(newRule)
        return newRule
    }

    func removeKeyRule(_ id: UUID) {
        config.keyBindings.removeAll { $0.id == id }
    }

    // MARK: - Launcher & Clipboard

    func toggleLauncher(mode: LauncherSearchMode = .all) {
        launcherController.toggle(mode: mode)
    }

    func updateLauncherConfig(_ cfg: LauncherConfig, from oldCfg: LauncherConfig? = nil) {
        launcherController.viewModel.maxVisibleResults = max(3, min(12, cfg.maxVisibleResults))
        launcherController.viewModel.windowScale = max(0.75, min(1.4, cfg.uiScale))
        launcherController.viewModel.widthScale = max(0.7, min(1.5, cfg.widthScale))
        launcherController.viewModel.backdropOpacity = max(0.0, min(0.85, cfg.backdropOpacity))
        launcherController.viewModel.terminalWidth = max(540, min(1440, cfg.terminalWidth))
        launcherController.viewModel.terminalHeight = max(320, min(960, cfg.terminalHeight))
        if oldCfg?.terminalWidth != cfg.terminalWidth || oldCfg?.terminalHeight != cfg.terminalHeight {
            launcherController.updateTerminalDimensionsIfVisible()
        }

        if oldCfg == nil || oldCfg?.includeSystemSettings != cfg.includeSystemSettings {
            appIndexService.update(includeSystemSettings: cfg.includeSystemSettings)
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
            syncLauncherHotKeys()
        }
        if oldCfg == nil || oldCfg?.enabled != cfg.enabled || oldCfg?.hotkey != cfg.hotkey {
            refreshLauncherHotkeyConflicts()
        }
    }

    func syncLauncherHotKeys() {
        guard !servicePolicy.paused else { return }
        // Production uses InputEngine's existing CGEventTap (zero extra listeners).
        // Staging (or when Accessibility is not yet granted) uses zero-polling Carbon RegisterEventHotKey.
        let useCarbonFallback = isStaging || !inputEngine.isTapActive
        if useCarbonFallback && config.launcher.enabled {
            globalHotKeyRegistrar.configure(launcher: config.launcher)
        } else {
            globalHotKeyRegistrar.unregisterAll()
        }
    }

    func clearClipboardHistory() {
        clipboardMonitor.clearHistory()
    }

    func openNotesBoard() {
        notesBoardWindowController.show()
    }

    func isClosableAuxiliaryWindow(_ window: NSWindow) -> Bool {
        notesBoardWindowController.owns(window) || floatingNotesController.owns(window)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
