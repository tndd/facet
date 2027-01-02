import SwiftUI
import AppKit
import ServiceManagement
import FacetCore
import AntiSleepCore

/// 各ドメインの Coordinator を組み立て、画面が参照する状態と操作の窓口になる。
@MainActor
final class AppState: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            configSaver.schedule(config)
            notes.apply(config.notes, from: oldValue.notes)
            sound.apply(config.sound)
            if config.notes.quickNotePrefixes != oldValue.notes.quickNotePrefixes {
                launcher.viewModel.quickNotePrefixes = config.notes.quickNotePrefixes
            }
            onConfigChanged?(oldValue, config)
        }
    }
    @Published var selectedTab: SettingsTab = .dashboard {
        didSet {
            monitoring.updateSamplingCadence()
            updateForceTouchLiveGate()
            if (selectedTab == .performance || selectedTab == .battery) && isSettingsWindowVisible {
                monitoring.sampleOnce()
                monitoring.refreshHeavyDashboardData(forcePowerlog: false)
            } else if selectedTab == .menuBar && isSettingsWindowVisible {
                refreshDrawerList()
            } else if selectedTab == .dashboard && isSettingsWindowVisible {
                refreshConflicts()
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
    /// ログイン時起動の登録・解除がうまくいかなかった理由。
    @Published var launchAtLoginIssue: LaunchAtLoginIssue?
    @Published private(set) var recoveryNotice: RecoveryNotice?

    /// Environment holding staging flag, isolated UserDefaults suite, and storage paths.
    let environment: AppEnvironment
    var isStaging: Bool { environment.isStaging }

    let actions = SystemActions()
    let inputEngine: InputEngine
    let forceTouchMonitor: ForceTouchMonitor

    private let monitoring: TelemetryCoordinator
    private let antiSleep: AntiSleepCoordinator
    private let menuDrawer: DrawerCoordinator
    let shelf: ShelfCoordinator
    private let launcher: LauncherCoordinator
    private let notes: NotesCoordinator
    let sound: SoundCoordinator
    let keyCapture: KeyCaptureController

    /// Isolated observable stores so 2s telemetry ticks, 60Hz trackpad updates, and clipboard copies
    /// never invalidate unrelated settings panes.
    var telemetry: LiveTelemetryStore { monitoring.telemetry }
    var analytics: PowerAnalyticsStore { monitoring.analytics }
    let trackpad = TrackpadTelemetryStore()
    var drawer: DrawerStore { menuDrawer.store }
    var launcherStats: LauncherSettingsStore { launcher.stats }
    var noteStore: NoteStore { notes.store }
    var soundStore: SoundStore { sound.store }

    private let systemEvents = SystemEventObserver()
    private var isSettingsWindowVisible = false
    private var isPopoverVisible = false
    private var servicePolicy = ServicePolicy()
    private var wakeRefresh: Task<Void, Never>?
    private var needsBackfill = false
    private var servicesRunning = false
    private let configSaver: ConfigAutosaver

    var onConfigChanged: ((AppConfig, AppConfig) -> Void)?
    var onStatusVisualsChanged: (() -> Void)?
    var onRequestOpenSettings: ((SettingsTab?) -> Void)?

    init(environment: AppEnvironment = .current()) {
        self.environment = environment
        configSaver = ConfigAutosaver(defaults: environment.defaults)
        let staging = environment.isStaging

        let loaded = environment.loadInitialConfig()
        self.config = loaded

        let inputEngine = InputEngine(config: loaded, actions: actions)
        self.inputEngine = inputEngine
        let actionsRef = actions
        self.forceTouchMonitor = ForceTouchMonitor(config: loaded.forceTouch) { action in
            if !staging {
                actionsRef.perform(action)
            }
        }

        self.monitoring = TelemetryCoordinator(batteryHistoryURL: environment.batteryHistoryURL)
        self.antiSleep = AntiSleepCoordinator(isStaging: staging)
        self.sound = SoundCoordinator(processingAllowed: !staging)
        self.menuDrawer = DrawerCoordinator(engine: StorageEngine(defaults: environment.defaults))
        self.shelf = ShelfCoordinator(engine: ShelfEngine(defaults: environment.defaults))
        self.launcher = LauncherCoordinator(environment: environment, config: loaded, inputEngine: inputEngine, actions: actions)
        weak var weakSelf: AppState?
        self.notes = NotesCoordinator(
            environment: environment,
            config: loaded.notes,
            onScaleChange: { weakSelf?.config.notes.detailUIScale = $0 },
            onOpenSettings: { weakSelf?.onRequestOpenSettings?(.notes) }
        )
        self.keyCapture = KeyCaptureController(inputEngine: inputEngine, isStaging: staging)
        weakSelf = self

        wireCoordinators()
    }

    private func wireCoordinators() {
        actions.onToggleAntiSleep = { [weak self] in self?.toggleAntiSleep() }
        forceTouchMonitor.onLiveTelemetry = { [weak self] fingers, stage, pressure in
            self?.trackpad.update(fingers: fingers, stage: stage, pressure: pressure)
        }
        let visualsChanged: () -> Void = { [weak self] in self?.onStatusVisualsChanged?() }

        monitoring.context = { [weak self] in
            guard let self else { return .init() }
            return .init(settingsVisible: isSettingsWindowVisible, popoverVisible: isPopoverVisible,
                         selectedTab: selectedTab, menuBarMode: config.menuBarMode, policy: servicePolicy)
        }
        monitoring.onTick = { [weak self] in
            guard let self else { return }
            // Avoid polling TCC every tick once Accessibility permission is granted and tap is active.
            if !accessibilityTrusted || !tapActive {
                refreshPermissionsIfNeeded()
            }
        }
        monitoring.onStatusVisualsChanged = visualsChanged

        antiSleep.onStateChange = { [weak self] in self?.antiSleepState = $0 }
        antiSleep.onHelperAvailability = { [weak self] in self?.helperAvailable = $0 }
        antiSleep.onStatusVisualsChanged = visualsChanged

        menuDrawer.engine.ownIconIsHidden = { [weak self] in self?.config.menuBarMode == .hidden }
        menuDrawer.engine.mover.onMovingChanged = { [weak self] moving in
            self?.inputEngine.setBypassForDrawer(moving)
        }
        menuDrawer.canReconcile = { [weak self] in
            guard let self else { return false }
            return servicesRunning && !servicePolicy.paused
        }
        menuDrawer.needsList = { [weak self] in
            guard let self else { return false }
            return isSettingsWindowVisible && (selectedTab == .menuBar || selectedTab == .dashboard)
        }
        menuDrawer.checkConflicts = { [weak self] in
            guard let self else { return true }
            refreshConflicts()
            return conflictingApps.contains(ConflictingApps.menuDrawer)
        }
        menuDrawer.onStatusVisualsChanged = visualsChanged

        shelf.engine.onMovingChanged = { [weak self] moving in
            self?.inputEngine.setBypassForDrawer(moving)
        }
        shelf.canReconcile = { [weak self] in
            guard let self else { return false }
            return servicesRunning && !servicePolicy.paused && !usesLegacyDrawer
                && !conflictingApps.contains(ConflictingApps.menuDrawer)
        }
        shelf.onCountChanged = visualsChanged

        launcher.config = { [weak self] in self?.config.launcher ?? LauncherConfig() }
        launcher.isPaused = { [weak self] in self?.servicePolicy.paused ?? true }
        launcher.onOpenSettings = { [weak self] in self?.onRequestOpenSettings?(.launcher) }
        launcher.onOpenNotesBoard = { [weak self] in self?.openNotesBoard() }
        launcher.onSaveQuickNote = { [weak self] body, color in
            self?.notes.saveQuickNote(body, color: color) ?? false
        }
    }

    // MARK: - Lifecycle

    func startServices() {
        guard !servicesRunning else { return }
        servicesRunning = true
        refreshPermissionsAndEngines()
        forceTouchMonitor.start()
        multitouchDevices = forceTouchMonitor.attachedDeviceCount
        notes.start()
        launcher.start()
        sound.start(config: config.sound)

        // Initial sample + Powerlog backfill for pre-launch 24h battery history & per-app energy
        monitoring.sampleOnce()
        monitoring.refreshPowerlogData(includeBatteryBackfill: true)
        updateSamplingCadence()

        systemEvents.observePower { [weak self] in self?.handlePowerEvent($0) }

        // In staging preview mode, skip system-wide power assertions & MenuDrawer auto-reconcile
        // so it runs cleanly side-by-side with production /Applications/Facet.app!
        if isStaging {
            refreshConflicts()
            return
        }

        systemEvents.observeAccessibilityChange { [weak self] in self?.refreshPermissionsAndEngines() }

        // Start AntiSleep protection only if configured; powerTimer runs on demand while active.
        if config.antiSleepOnLaunch {
            setAntiSleepEnabled(true)
        }

        // Debounced reconcile on app launch/quit and display changes; skips expensive StatusWindows AX IPC
        // when no drawer icons are stored/saved and the Menu Bar settings pane is not open.
        systemEvents.observeAppLaunchAndQuit { [weak self] in
            self?.menuDrawer.scheduleReconcile(delayNanoseconds: 1_000_000_000)
            self?.shelf.scheduleReconcile(delayNanoseconds: 1_500_000_000)
        }
        systemEvents.observeScreenChange { [weak self] in
            self?.menuDrawer.scheduleReconcile(delayNanoseconds: 300_000_000)
            self?.shelf.scheduleReconcile(delayNanoseconds: 800_000_000)
        }

        refreshConflicts()
        shelf.scheduleReconcile(delayNanoseconds: 1_200_000_000)
        if menuDrawer.engine.hasStoredOrSavedItems {
            menuDrawer.scheduleReconcile(delayNanoseconds: 800_000_000)
        }
    }

    private func handlePowerEvent(_ event: ServicePolicy.Event) {
        guard servicesRunning else { return }
        if event == .sleeping { needsBackfill = true }
        if event == .awake { sound.restart() }
        switch servicePolicy.handle(event) {
        case .unchanged: return
        case .pause:
            wakeRefresh?.cancel()
            updateSamplingCadence()
            forceTouchMonitor.pauseForSleep()
            inputEngine.suspendTaps()
            launcher.suspend()
            monitoring.flush()
            noteStore.flush()
            configSaver.flush()
        case .resume:
            refreshPermissionsAndEngines()
            launcher.resume()
            forceTouchMonitor.resumeFromSleep()
            multitouchDevices = forceTouchMonitor.attachedDeviceCount
            updateSamplingCadence()
            monitoring.sampleOnce()
            if needsBackfill {
                wakeRefresh = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    guard let self, servicesRunning, !servicePolicy.paused else { return }
                    needsBackfill = false
                    monitoring.refreshPowerlogData(includeBatteryBackfill: true)
                }
            }
        }
    }

    func shutdownServices() async {
        servicesRunning = false
        wakeRefresh?.cancel()
        menuDrawer.stop()
        monitoring.stop()
        sound.stop()
        antiSleep.stopMonitoring()
        configSaver.flush()
        systemEvents.stop()
        forceTouchMonitor.stop()
        launcher.stop()
        noteStore.flush()
        if isStaging {
            return
        }
        inputEngine.stop()
        await shelf.shutdown()
        try? await menuDrawer.engine.restoreAll(keepSelection: true)
        await antiSleep.shutdown()
    }

    // MARK: - Recovered Data

    func refreshRecoveryNotice() {
        recoveryNotice = RecoveryNotice.pending(
            historyFiles: [environment.clipboardHistoryURL, environment.frecencyURL, environment.batteryHistoryURL],
            defaults: environment.defaults
        )
    }

    func acknowledgeRecoveryNotice() {
        recoveryNotice?.acknowledge(in: environment.defaults)
        recoveryNotice = nil
    }

    // MARK: - Permissions & Conflicts

    func refreshConflicts() {
        conflictingApps = ConflictingApps.runningLabels()
        refreshLauncherHotkeyConflicts()
    }

    func refreshLauncherHotkeyConflicts() {
        launcher.refreshHotKeyConflicts()
    }

    func terminateConflictingApps() {
        ConflictingApps.terminateAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshConflicts()
            self?.refreshDrawerList()
        }
    }

    func refreshPermissionsAndEngines() {
        let trusted = AXIsProcessTrusted()
        antiSleep.refreshHelperAvailability(force: false)
        refreshLaunchAtLogin()
        refreshRecoveryNotice()
        applyAccessibilityTrust(trusted)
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
            launcher.clipboardMonitor.setHasTapCopyDetector(false)
            return
        }
        // 権限がないときも呼び、残っているタップとキー割当を解除させる。
        tapActive = inputEngine.start()
        if tapActive {
            inputEngine.resumeTaps()
            forceTouchMonitor.refreshPermissionsIfNeeded()
        }
        launcher.clipboardMonitor.setHasTapCopyDetector(tapActive)
        launcher.syncHotKeys()
    }

    func promptAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Monitoring

    func setSettingsWindowVisible(_ visible: Bool) {
        guard isSettingsWindowVisible != visible else { return }
        isSettingsWindowVisible = visible
        updateSamplingCadence()
        updateForceTouchLiveGate()
        if visible {
            monitoring.settingsBecameVisible()
            if selectedTab == .menuBar || selectedTab == .dashboard {
                refreshDrawerList()
            }
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        updateSamplingCadence()
        if visible {
            monitoring.popoverBecameVisible()
        }
    }

    func updateSamplingCadence() {
        monitoring.updateSamplingCadence()
    }

    func refreshHeavyDashboardData(forcePowerlog: Bool) {
        monitoring.refreshHeavyDashboardData(forcePowerlog: forcePowerlog)
    }

    func runSleepDiagnosis() {
        monitoring.runSleepDiagnosis()
    }

    private func updateForceTouchLiveGate() {
        let active = isSettingsWindowVisible && selectedTab == .keys
        forceTouchMonitor.setLiveTelemetryActive(active)
    }

    // MARK: - Anti-Sleep

    func toggleAntiSleep() {
        setAntiSleepEnabled(!antiSleepState.enabled)
    }

    func setAntiSleepEnabled(_ enabled: Bool) {
        antiSleep.setEnabled(enabled)
    }

    // MARK: - MenuDrawer

    /// 以前の方式で収納したアイコンが残っている間は、二段目と混ぜない。
    var usesLegacyDrawer: Bool { menuDrawer.engine.hasStoredOrSavedItems }

    func refreshDrawerList() {
        menuDrawer.refreshList()
    }

    func toggleDrawerIcon(_ icon: MenuIcon) {
        guard !shelf.engine.isActive else {
            drawer.statusMessage = "二段目を使用中です。メニューバーの「収納」から「整理」を開いてください"
            return
        }
        menuDrawer.toggle(icon)
    }

    func restoreAllDrawerIcons() {
        menuDrawer.restoreAll()
    }

    // MARK: - Launcher & Clipboard

    func toggleLauncher(mode: LauncherSearchMode = .all) {
        launcher.toggle(mode: mode)
    }

    func updateLauncherConfig(_ cfg: LauncherConfig, from oldCfg: LauncherConfig? = nil) {
        launcher.apply(cfg, from: oldCfg)
    }

    func clearClipboardHistory() {
        launcher.clipboardMonitor.clearHistory()
    }

    func openNotesBoard() {
        notes.openBoard()
    }

    func isClosableAuxiliaryWindow(_ window: NSWindow) -> Bool {
        notes.owns(window)
    }
}
