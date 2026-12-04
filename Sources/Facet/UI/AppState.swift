import AppKit
import Combine
import ServiceManagement
import FacetCore
import MonitorCore
import AntiSleepCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case dashboard = "ダッシュボード"
    case keys = "キー＆トリガー"
    case mouse = "ウィンドウ＆マウス"
    case menuBar = "メニューバー＆収納"
    case general = "一般"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.33percent"
        case .keys: return "keyboard"
        case .mouse: return "computermouse"
        case .menuBar: return "menubar.rectangle"
        case .general: return "gearshape"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            ConfigStore.save(config)
            onConfigChanged?(config)
        }
    }
    @Published var selectedTab: SettingsTab = .dashboard
    @Published var snapshot: Snapshot = Snapshot()
    @Published var antiSleepState: ProtectionSwitchState = ProtectionSwitchState(enabled: false, protection: nil)
    @Published var accessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published var tapActive: Bool = false
    @Published var multitouchDevices: Int32 = 0
    @Published var liveFingers: Int = 0
    @Published var liveStage: Int = 0
    @Published var livePressure: Double = 0
    @Published var helperAvailable: Bool = PowerHelper.availablePath() != nil

    @Published var drawerIcons: [MenuIcon] = []
    @Published var drawerHiddenIDs: Set<CGWindowID> = []
    @Published var drawerBusy: Bool = false
    @Published var drawerStatusMessage: String?
    @Published var conflictingApps: [String] = []

    @Published var capturingRuleID: UUID?
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    let batteryHistory: BatteryHistory
    let storageEngine: StorageEngine
    let actions = SystemActions()
    let inputEngine: InputEngine
    let forceTouchMonitor: ForceTouchMonitor

    private nonisolated let sampler = Sampler()
    private let samplerQueue = DispatchQueue(label: "facet.monitor.sampler", qos: .utility)
    private let powerQueue = DispatchQueue(label: "facet.power.serial", qos: .utility)
    private nonisolated let systemPower = SystemPower()
    private nonisolated let protectionSwitch: ProtectionSwitch
    private var monitorTimer: Timer?
    private var powerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    var onConfigChanged: ((AppConfig) -> Void)?
    var onStatusVisualsChanged: (() -> Void)?
    var onRequestOpenSettings: ((SettingsTab?) -> Void)?

    init() {
        let loaded = ConfigStore.load()
        self.config = loaded

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Facet", isDirectory: true)
        self.batteryHistory = BatteryHistory(url: appSupport.appendingPathComponent("battery.json"))
        self.storageEngine = StorageEngine()

        let powerRef = self.systemPower
        self.protectionSwitch = ProtectionSwitch { ProtectionSession(backend: powerRef) }

        self.inputEngine = InputEngine(config: loaded, actions: self.actions)
        let actionsRef = self.actions
        self.forceTouchMonitor = ForceTouchMonitor(config: loaded.forceTouch) { action in
            actionsRef.perform(action)
        }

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
    }

    func startServices() {
        refreshPermissionsAndEngines()
        forceTouchMonitor.start()
        multitouchDevices = forceTouchMonitor.attachedDeviceCount

        // Sample CPU/GPU/RAM/Battery every 2 seconds (MenuPup pattern)
        sampleOnce()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleOnce()
                self?.refreshPermissionsIfNeeded()
            }
        }

        // Reconcile AntiSleep protection every 2 seconds (AntiSleep pattern)
        if config.antiSleepOnLaunch {
            setAntiSleepEnabled(true)
        }
        powerTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileAntiSleep()
            }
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
        powerTimer?.invalidate()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        forceTouchMonitor.stop()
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
        if accessibilityTrusted {
            tapActive = inputEngine.start()
        } else {
            tapActive = false
        }
        helperAvailable = PowerHelper.availablePath() != nil
    }

    private func refreshPermissionsIfNeeded() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
            if trusted {
                tapActive = inputEngine.start()
            } else {
                tapActive = false
            }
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

    // MARK: - Monitoring
    private func sampleOnce() {
        samplerQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.sampler.sample()
            DispatchQueue.main.async {
                self.snapshot = snap
                if let b = snap.battery {
                    self.batteryHistory.record(BatterySample(date: snap.date, level: b.level, charging: b.charging))
                }
                self.onStatusVisualsChanged?()
            }
        }
    }

    // MARK: - Anti-Sleep
    func toggleAntiSleep() {
        setAntiSleepEnabled(!antiSleepState.enabled)
    }

    func setAntiSleepEnabled(_ enabled: Bool) {
        powerQueue.async { [weak self] in
            guard let self else { return }
            let state = self.protectionSwitch.setEnabled(enabled)
            DispatchQueue.main.async {
                self.antiSleepState = state
                self.helperAvailable = PowerHelper.availablePath() != nil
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

    // MARK: - Key Bindings Helpers
    func startKeyCapture(for ruleID: UUID) {
        capturingRuleID = ruleID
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

    func addNewKeyRule() {
        let newRule = KeyBindingRule(keyCode: 96, keyLabel: "F5", action: .toggleAppearance)
        config.keyBindings.append(newRule)
    }

    func removeKeyRule(_ id: UUID) {
        config.keyBindings.removeAll { $0.id == id }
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
