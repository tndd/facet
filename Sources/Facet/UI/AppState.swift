import SwiftUI
import AppKit
import Combine
import ServiceManagement
import FacetCore
import MonitorCore
import AntiSleepCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case dashboard = "概要"
    case launcher = "ランチャー"
    case notes = "メモ"
    case performance = "パフォーマンス"
    case battery = "バッテリー"
    case keys = "キーとジェスチャー"
    case mouse = "ウィンドウとマウス"
    case menuBar = "メニューバー"
    case general = "一般"

    var id: String { rawValue }
    var title: String { rawValue }

    var symbol: String {
        switch self {
        case .dashboard:   return "square.grid.2x2.fill"
        case .launcher:    return "magnifyingglass"
        case .notes:       return "note.text"
        case .performance: return "gauge.with.dots.needle.33percent"
        case .battery:     return "battery.100percent.bolt"
        case .keys:        return "keyboard"
        case .mouse:       return "computermouse.fill"
        case .menuBar:     return "menubar.rectangle"
        case .general:     return "gearshape.fill"
        }
    }

    var badgeColors: (top: Color, bottom: Color) {
        switch self {
        case .dashboard:   return (Color(red: 0.20, green: 0.52, blue: 1.00), Color(red: 0.10, green: 0.36, blue: 0.92))
        case .launcher:    return (Color(red: 0.26, green: 0.64, blue: 0.98), Color(red: 0.14, green: 0.42, blue: 0.90))
        case .notes:       return (Color(red: 0.98, green: 0.80, blue: 0.22), Color(red: 0.92, green: 0.62, blue: 0.10))
        case .performance: return (Color(red: 1.00, green: 0.56, blue: 0.18), Color(red: 0.90, green: 0.36, blue: 0.12))
        case .battery:     return (Color(red: 0.24, green: 0.78, blue: 0.36), Color(red: 0.11, green: 0.60, blue: 0.26))
        case .keys:        return (Color(red: 0.36, green: 0.44, blue: 0.98), Color(red: 0.25, green: 0.29, blue: 0.85))
        case .mouse:       return (Color(red: 0.68, green: 0.36, blue: 0.96), Color(red: 0.52, green: 0.20, blue: 0.84))
        case .menuBar:     return (Color(red: 0.16, green: 0.72, blue: 0.70), Color(red: 0.08, green: 0.54, blue: 0.56))
        case .general:     return (Color(red: 0.62, green: 0.64, blue: 0.67), Color(red: 0.45, green: 0.47, blue: 0.50))
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            ConfigStore.save(config, to: configDefaults)
            onConfigChanged?(config)
        }
    }
    @Published var selectedTab: SettingsTab = .dashboard {
        didSet {
            updateSamplingCadence()
            updateForceTouchLiveGate()
            if (selectedTab == .performance || selectedTab == .battery) && isSettingsWindowVisible {
                sampleOnce()
                refreshHeavyDashboardData(forcePowerlog: false)
            }
        }
    }
    @Published var snapshot: Snapshot = Snapshot()
    @Published var eCoreHistory: [Double] = []
    @Published var pCoreHistory: [Double] = []
    @Published var gpuHistory: [Double] = []
    @Published var powerHistory: [Double] = []
    @Published var topMemoryProcesses: [TopMemoryProcess] = []
    @Published var batterySummary: BatterySummary = BatterySummary()
    @Published var batterySlopeStats: BatteryDrainSlopeStats = BatteryDrainSlopeStats()
    @Published var screenOnHours: [ScreenOnHourBucket] = []
    @Published var appEnergyItems: [AppEnergyItem] = []
    @Published var appEnergyTotalJoules: Double = 0
    @Published var appPowerRates: [AppPowerRateItem] = []
    @Published var idleDrainReport: IdleDrainReport = IdleDrainReport()
    @Published var batteryIdleReport: IdleDrainReport = IdleDrainReport()
    @Published var sleepPreventers: [SleepPreventer] = []
    @Published var sleepDiagnosis: SleepLogSummary?
    @Published var sleepDiagnosisRunning: Bool = false
    @Published var energyWindowHours: Double = 24.0 {
        didSet {
            if energyWindowHours != oldValue {
                refreshPowerlogData(includeBatteryBackfill: false)
            }
        }
    }
    @Published var antiSleepState: ProtectionSwitchState = ProtectionSwitchState(enabled: false, protection: nil)
    @Published var accessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published var tapActive: Bool = false
    @Published var multitouchDevices: Int32 = 0
    @Published var liveFingers: Int = 0
    @Published var liveStage: Int = 0
    @Published var livePressure: Double = 0
    @Published var helperAvailable: Bool = false

    @Published var drawerIcons: [MenuIcon] = []
    @Published var drawerHiddenIDs: Set<CGWindowID> = []
    @Published var drawerBusy: Bool = false
    @Published var drawerStatusMessage: String?
    @Published var conflictingApps: [String] = []
    @Published var launcherHotkeyConflicts: [String] = []

    @Published var capturingRuleID: UUID?
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @Published var launcherIndexedAppCount: Int = 0
    @Published var clipboardHistoryCount: Int = 0

    /// True when launched as the isolated staging preview bundle (`dev.tndd.Facet.staging` or `--staging`).
    /// Prevents clobbering a running production `/Applications/Facet.app` (`hidutil`, `CGEventTap`, `MenuDrawer`, power assertions).
    let isStaging: Bool
    private let configDefaults: UserDefaults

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
    private let powerQueue = DispatchQueue(label: "facet.power.serial", qos: .utility)
    private nonisolated let systemPower = SystemPower()
    private nonisolated let protectionSwitch: ProtectionSwitch
    private var monitorTimer: Timer?
    private var monitorInterval: TimeInterval = 0
    private var powerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isSettingsWindowVisible = false
    private var isPopoverVisible = false
    private var isDisplayOrSystemAsleep = false
    private var lastPowerlogFetch: Date = .distantPast
    private var lastTopMemFetch: Date = .distantPast
    private var lastHelperCheckDate: Date = .distantPast
    private var cachedLastCharged: (date: Date, percent: Int)?
    private var powerlogScreenOnMap: [Int: Double] = [:] // hourKey -> minutes
    private var liveScreenOnMap: [Int: Double] = [:]     // hourKey -> minutes
    private var lastScreenOnTick: Date?
    private var sampleTickCounter: Int = 0

    var onConfigChanged: ((AppConfig) -> Void)?
    var onStatusVisualsChanged: (() -> Void)?
    var onRequestOpenSettings: ((SettingsTab?) -> Void)?

    init() {
        let staging = (Bundle.main.bundleIdentifier?.hasSuffix(".staging") == true)
            || CommandLine.arguments.contains("--staging")
        self.isStaging = staging

        let defaults: UserDefaults
        if staging, let stagingSuite = UserDefaults(suiteName: "dev.tndd.Facet.staging") {
            defaults = stagingSuite
        } else {
            defaults = .standard
        }
        self.configDefaults = defaults

        // On first staging launch, seed from production config (read-only) so the user previews their real bindings
        let loaded: AppConfig
        if staging, defaults.data(forKey: "facet.appConfig.v1") == nil,
           let prodSuite = UserDefaults(suiteName: "dev.tndd.Facet") {
            loaded = ConfigStore.load(from: prodSuite)
        } else {
            loaded = ConfigStore.load(from: defaults)
        }
        self.config = loaded

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Facet", isDirectory: true)
        self.batteryHistory = BatteryHistory(url: appSupport.appendingPathComponent("battery.json"))
        self.storageEngine = StorageEngine()
        let clipboardFile = staging ? "clipboard-staging.json" : "clipboard.json"
        let frecencyFile = staging ? "frecency-staging.json" : "frecency.json"
        self.clipboardMonitor = ClipboardMonitor(
            maxItems: loaded.launcher.clipboardMaxItems,
            url: appSupport.appendingPathComponent(clipboardFile)
        )
        self.launcherFrecency = FrecencyStore(url: appSupport.appendingPathComponent(frecencyFile))
        self.clipboardHistoryCount = self.clipboardMonitor.store.entries.count

        let powerRef = self.systemPower
        self.protectionSwitch = ProtectionSwitch { ProtectionSession(backend: powerRef) }

        self.inputEngine = InputEngine(config: loaded, actions: self.actions)
        let actionsRef = self.actions
        self.forceTouchMonitor = ForceTouchMonitor(config: loaded.forceTouch) { action in
            if !staging {
                actionsRef.perform(action)
            }
        }

        self.noteStore = NoteStore(isStaging: staging)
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
        self.inputEngine.forceTouchMonitor = self.forceTouchMonitor
        self.forceTouchMonitor.onLiveTelemetry = { [weak self] fingers, stage, pressure in
            self?.liveFingers = fingers
            self?.liveStage = stage
            self?.livePressure = pressure
        }

        let launcherVM = LauncherViewModel(
            appIndex: self.appIndexService,
            fileSearch: self.spotlightFileSearch,
            clipboardMonitor: self.clipboardMonitor,
            frecency: self.launcherFrecency,
            maxVisibleResults: loaded.launcher.maxVisibleResults,
            windowScale: loaded.launcher.uiScale,
            widthScale: loaded.launcher.widthScale
        )
        self.launcherController = LauncherPanelController(
            viewModel: launcherVM,
            actions: self.actions,
            isStaging: staging,
            getConfig: { [weak self] in self?.config.launcher ?? LauncherConfig() },
            onOpenFacetSettings: { [weak self] in self?.onRequestOpenSettings?(.launcher) },
            onSaveQuickNote: { [weak self] rawBody, color in
                let parsed = NoteTagParser.parseQuickNote(rawBody)
                self?.noteStore.createNote(
                    title: "",
                    body: parsed.body,
                    color: color,
                    labels: parsed.tags,
                    isFloating: false
                )
            },
            onOpenNotesBoard: { [weak self] in self?.openNotesBoard() }
        )
        self.floatingNotesController = FloatingNoteWindowController(
            store: self.noteStore,
            onOpenBoard: { [weak self] in self?.openNotesBoard() }
        )
        self.notesBoardWindowController = NotesBoardWindowController(store: self.noteStore)

        self.appIndexService.onIndexUpdated = { [weak self] count in
            self?.launcherIndexedAppCount = count
        }
        self.clipboardMonitor.onChanged = { [weak self] in
            guard let self else { return }
            self.clipboardHistoryCount = self.clipboardMonitor.store.entries.count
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
        refreshPermissionsAndEngines()
        forceTouchMonitor.start()
        multitouchDevices = forceTouchMonitor.attachedDeviceCount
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

        // Pause background timers & multitouch while display/system sleeps; resume cleanly on wake.
        for sleepNotif in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspaceObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: sleepNotif,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.isDisplayOrSystemAsleep = true
                        self.updateSamplingCadence()
                        self.forceTouchMonitor.pauseForSleep()
                        self.clipboardMonitor.setAsleep(true)
                        self.launcherFrecency.flush()
                        self.batteryHistory.flush()
                        self.noteStore.flush()
                    }
                }
            )
        }

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isDisplayOrSystemAsleep = false
                    self.forceTouchMonitor.resumeFromSleep()
                    self.clipboardMonitor.setAsleep(false)
                    self.updateSamplingCadence()
                    self.sampleOnce()
                }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isDisplayOrSystemAsleep = false
                    self.forceTouchMonitor.resumeFromSleep()
                    self.clipboardMonitor.setAsleep(false)
                    self.updateSamplingCadence()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    self.refreshPowerlogData(includeBatteryBackfill: true)
                }
            }
        )

        // In staging preview mode, skip system-wide power assertions & MenuDrawer auto-reconcile
        // so it runs cleanly side-by-side with production /Applications/Facet.app!
        if isStaging {
            refreshConflicts()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.refreshDrawerList()
            }
            return
        }

        // Start AntiSleep protection only if configured; powerTimer runs on demand while active.
        if config.antiSleepOnLaunch {
            setAntiSleepEnabled(true)
        }

        // Reconcile saved MenuDrawer hidden icons on launch, app launch/quit, and display changes
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        self?.refreshConflicts()
                        if self?.conflictingApps.contains("MenuDrawer") == false {
                            try? await self?.storageEngine.reconcile()
                        }
                        self?.refreshDrawerList()
                    }
                }
            )
        }
        workspaceObservers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    if self?.conflictingApps.contains("MenuDrawer") == false {
                        try? await self?.storageEngine.reconcile()
                    }
                    self?.refreshDrawerList()
                }
            }
        )

        refreshConflicts()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshDrawerList()
            Task { [weak self] in
                if self?.conflictingApps.contains("MenuDrawer") == false {
                    try? await self?.storageEngine.reconcile()
                }
            }
        }
    }

    func shutdownServices() async {
        monitorTimer?.invalidate()
        monitorTimer = nil
        powerTimer?.invalidate()
        powerTimer = nil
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
        let watched: [(String, String)] = [
            ("local.codex.MenuDrawer", "MenuDrawer"),
            ("com.hegenberg.BetterTouchTool", "BetterTouchTool"),
            ("com.lujjjh.LinearMouse", "LinearMouse")
        ]
        var found: [String] = []
        for (bundle, label) in watched {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
                found.append(label)
            }
        }
        conflictingApps = found
        refreshLauncherHotkeyConflicts()
    }

    func refreshLauncherHotkeyConflicts() {
        guard config.launcher.enabled else {
            launcherHotkeyConflicts = []
            return
        }
        launcherHotkeyConflicts = ShortcutConflictDetector.conflicts(for: config.launcher.hotkey)
    }

    func terminateConflictingApps() {
        let bundles = ["local.codex.MenuDrawer", "com.hegenberg.BetterTouchTool", "com.lujjjh.LinearMouse"]
        for bundle in bundles {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                app.terminate()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshConflicts()
            self?.refreshDrawerList()
        }
    }

    func refreshPermissionsAndEngines() {
        accessibilityTrusted = AXIsProcessTrusted()
        refreshHelperAvailabilityAsync(force: false)
        if isStaging {
            tapActive = accessibilityTrusted
            forceTouchMonitor.setTapDeliversPressure(false)
            clipboardMonitor.setHasTapCopyDetector(false)
            return
        }
        if accessibilityTrusted {
            tapActive = inputEngine.start()
        } else {
            tapActive = false
        }
        forceTouchMonitor.setTapDeliversPressure(tapActive)
        clipboardMonitor.setHasTapCopyDetector(tapActive)
        syncLauncherHotKeys()
    }

    private func refreshHelperAvailabilityAsync(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastHelperCheckDate) >= 60.0 else { return }
        lastHelperCheckDate = now
        powerQueue.async { [weak self] in
            let available = PowerHelper.availablePath() != nil
            DispatchQueue.main.async {
                self?.helperAvailable = available
            }
        }
    }

    private func refreshPermissionsIfNeeded() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
            if isStaging {
                tapActive = trusted
                forceTouchMonitor.setTapDeliversPressure(false)
                clipboardMonitor.setHasTapCopyDetector(false)
                return
            }
            if trusted {
                tapActive = inputEngine.start()
            } else {
                tapActive = false
            }
            forceTouchMonitor.setTapDeliversPressure(tapActive)
            clipboardMonitor.setHasTapCopyDetector(tapActive)
            syncLauncherHotKeys()
        }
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
        isSettingsWindowVisible = visible
        updateSamplingCadence()
        updateForceTouchLiveGate()
        if visible && (selectedTab == .performance || selectedTab == .battery) {
            sampleOnce()
            refreshHeavyDashboardData(forcePowerlog: Date().timeIntervalSince(lastPowerlogFetch) > 45)
        }
    }

    func setPopoverVisible(_ visible: Bool) {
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
        if isDisplayOrSystemAsleep {
            monitorTimer?.invalidate()
            monitorTimer = nil
            monitorInterval = 0
            return
        }

        let needsFast = (isSettingsWindowVisible && selectedTab == .performance)
            || isPopoverVisible
            || (config.menuBarMode == .expanded)
        let viewingBattery = isSettingsWindowVisible && selectedTab == .battery
        // When no live UI is visible, macOS Powerlog already logs history at zero cost,
        // so a 5-minute heartbeat keeps memory & wakeups virtually zero.
        let desired: TimeInterval = needsFast ? 2.0 : (viewingBattery ? 10.0 : 300.0)
        guard abs(desired - monitorInterval) > 0.1 || monitorTimer == nil else { return }

        monitorTimer?.invalidate()
        monitorInterval = desired
        let timer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onMonitorTick()
            }
        }
        // Allow macOS timer coalescing to save significant wakeups & energy
        timer.tolerance = needsFast ? 0.4 : (viewingBattery ? 2.0 : 30.0)
        monitorTimer = timer
    }

    private func updatePowerTimer() {
        guard !isStaging && antiSleepState.enabled else {
            powerTimer?.invalidate()
            powerTimer = nil
            return
        }
        guard powerTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileAntiSleep()
            }
        }
        timer.tolerance = 1.5
        powerTimer = timer
    }

    private func updateForceTouchLiveGate() {
        let active = isSettingsWindowVisible && selectedTab == .keys
        forceTouchMonitor.setLiveTelemetryActive(active)
    }

    private func onMonitorTick() {
        sampleTickCounter += 1
        sampleOnce()
        // Avoid polling TCC every tick once Accessibility permission is granted and tap is active.
        if !accessibilityTrusted || !tapActive {
            refreshPermissionsIfNeeded()
        }

        if isSettingsWindowVisible && (selectedTab == .performance || selectedTab == .battery) {
            if selectedTab == .performance && Date().timeIntervalSince(lastTopMemFetch) >= 4.0 {
                refreshTopMemoryProcesses()
            }
            if Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
                refreshPowerlogData(includeBatteryBackfill: true)
            }
        }
    }

    func refreshHeavyDashboardData(forcePowerlog: Bool) {
        refreshTopMemoryProcesses()
        refreshSleepPreventers()
        if forcePowerlog || appEnergyItems.isEmpty || Date().timeIntervalSince(lastPowerlogFetch) >= 60.0 {
            refreshPowerlogData(includeBatteryBackfill: true)
        }
    }

    /// `pmset -g assertions` is cheap, so actionable sleep preventers ride the regular refresh.
    private func refreshSleepPreventers() {
        samplerQueue.async { [weak self] in
            let preventers = SleepDiagnostics.readActionablePreventers()
            DispatchQueue.main.async {
                self?.sleepPreventers = preventers
            }
        }
    }

    /// `pmset -g log` is tens of MB, so the wake-history diagnosis runs only on demand.
    func runSleepDiagnosis() {
        guard !sleepDiagnosisRunning else { return }
        sleepDiagnosisRunning = true
        samplerQueue.async { [weak self] in
            let summary = SleepDiagnostics.readLogSummary(now: Date(), hours: 24.0)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sleepDiagnosis = summary
                self.sleepDiagnosisRunning = false
            }
        }
    }

    private func sampleOnce() {
        let shouldNotifyVisuals = isPopoverVisible || config.menuBarMode == .expanded
        samplerQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.sampler.sample()
            DispatchQueue.main.async {
                self.snapshot = snap
                self.appendPulseHistories(from: snap)
                self.trackLiveScreenOn(now: snap.date)
                if let b = snap.battery {
                    self.batteryHistory.record(BatterySample(date: snap.date, level: b.level, charging: b.charging, isSleep: false))
                }
                if shouldNotifyVisuals {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    /// Lightweight live screen-on accumulator so the current (WAL-unflushed) hour bar updates smoothly in real time.
    private func trackLiveScreenOn(now: Date) {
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
        rebuildScreenOnHours(now: now)
    }

    private func rebuildScreenOnHours(now: Date) {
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
        screenOnHours = combined
            .sorted { $0.key < $1.key }
            .map { ScreenOnHourBucket(hourStart: Date(timeIntervalSince1970: Double($0.key) * 3600.0), minutes: $0.value) }
    }

    private func appendPulseHistories(from snap: Snapshot) {
        let maxPts = 22
        if let e = snap.cpuEfficiency ?? snap.cpu {
            eCoreHistory.append(e)
            if eCoreHistory.count > maxPts { eCoreHistory.removeFirst(eCoreHistory.count - maxPts) }
        }
        if let p = snap.cpuPerformance ?? snap.cpu {
            pCoreHistory.append(p)
            if pCoreHistory.count > maxPts { pCoreHistory.removeFirst(pCoreHistory.count - maxPts) }
        }
        if let g = snap.gpu {
            gpuHistory.append(g)
            if gpuHistory.count > maxPts { gpuHistory.removeFirst(gpuHistory.count - maxPts) }
        }
        if let w = snap.battery?.powerWatts {
            powerHistory.append(w)
            if powerHistory.count > maxPts { powerHistory.removeFirst(powerHistory.count - maxPts) }
        }
    }

    private func refreshTopMemoryProcesses() {
        lastTopMemFetch = Date()
        samplerQueue.async { [weak self] in
            let procs = Sampler.topMemoryProcesses(limit: 4)
            DispatchQueue.main.async {
                self?.topMemoryProcesses = procs
            }
        }
    }

    func refreshPowerlogData(includeBatteryBackfill: Bool) {
        lastPowerlogFetch = Date()
        let hours = energyWindowHours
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
                    if let d = backfill.lastChargedDate, let p = backfill.lastChargedPercent {
                        self.cachedLastCharged = (d, p)
                    }
                    self.batterySummary = BatteryHistory.summarize(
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
                    self.rebuildScreenOnHours(now: now)
                }
                if let slope = pl.slopeStats {
                    self.batterySlopeStats = slope
                }
                self.appEnergyItems = pl.energy.items
                self.appEnergyTotalJoules = pl.energy.totalJoules
                self.appPowerRates = pl.powerRates
                self.idleDrainReport = pl.idleReport
                if abs(hours - 24.0) < 0.1 || self.batteryIdleReport.stretches.isEmpty {
                    self.batteryIdleReport = pl.idleReport
                }
                if self.isPopoverVisible {
                    self.onStatusVisualsChanged?()
                }
            }
        }
    }

    private nonisolated static func resolveAppDisplay(forBundleID bundleID: String) -> (name: String, path: String?) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let bundle = Bundle(url: url)
            let display = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return (display, url.path)
        }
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
            ("com.apple.mobileassetd", "システムアセット更新"),
            ("com.apple.softwareupdated", "ソフトウェアアップデート"),
            ("com.apple.backupd", "Time Machine"),
            ("com.apple.installd", "インストーラ"),
            ("com.apple.dasd", "システムスケジューラ"),
            ("com.apple.opendirectoryd", "OpenDirectory")
        ]
        for entry in knownServices where bundleID.contains(entry.match) {
            return (entry.label, nil)
        }
        let lastSegment = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return (lastSegment, nil)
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
            let helperOK = PowerHelper.availablePath() != nil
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
                self.antiSleepState = state
                self.onStatusVisualsChanged?()
            }
        }
    }

    // MARK: - MenuDrawer
    func refreshDrawerList() {
        drawerIcons = storageEngine.items()
        drawerHiddenIDs = storageEngine.selectedIDs
        drawerBusy = storageEngine.isBusy
    }

    func toggleDrawerIcon(_ icon: MenuIcon) {
        let hide = !storageEngine.selectedIDs.contains(icon.id)
        drawerStatusMessage = nil
        drawerBusy = true
        Task {
            do {
                try await storageEngine.setHidden(icon, hide)
                drawerStatusMessage = hide ? "「\(icon.title)」を収納しました" : "「\(icon.title)」を取り出しました"
            } catch {
                drawerStatusMessage = error.localizedDescription
            }
            refreshDrawerList()
        }
    }

    func restoreAllDrawerIcons() {
        drawerStatusMessage = nil
        drawerBusy = true
        Task {
            do {
                try await storageEngine.restoreAll(keepSelection: false)
                drawerStatusMessage = "すべてのアイコンを取り出しました"
            } catch {
                drawerStatusMessage = error.localizedDescription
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

    func updateLauncherConfig(_ cfg: LauncherConfig) {
        launcherController.viewModel.maxVisibleResults = max(3, min(12, cfg.maxVisibleResults))
        launcherController.viewModel.windowScale = max(0.75, min(1.4, cfg.uiScale))
        launcherController.viewModel.widthScale = max(0.7, min(1.5, cfg.widthScale))
        appIndexService.update(includeSystemSettings: cfg.includeSystemSettings)
        clipboardMonitor.update(enabled: cfg.enabled && cfg.clipboardEnabled, maxItems: cfg.clipboardMaxItems)
        syncLauncherHotKeys()
        refreshLauncherHotkeyConflicts()
    }

    func syncLauncherHotKeys() {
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
