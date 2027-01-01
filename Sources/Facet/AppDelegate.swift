import AppKit
import SwiftUI
import FacetCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let state = AppState()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let dashboardView = DashboardPopoverView()
    private var settingsWindow: NSWindow?
    private var appearanceObservation: NSKeyValueObservation?
    private var localShortcutMonitor: Any?
    private let noteWarning = LauncherToast()
    private var isTerminating = false
    private var lastExpandedKey: MenuBarRenderer.ExpandedRenderKey?
    private var lastSingleIconAntiSleep: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 起動時の Apple Event はこの通知の処理中だけ参照できる。
        let launchedAsLoginItem = Self.isLoginItemLaunch(NSAppleEventManager.shared().currentAppleEvent)
        NSApp.setActivationPolicy(.accessory)
        setupMainMenuAndShortcuts()

        setupPopover()
        state.noteStore.onSaveFailure = { [weak self] in
            self?.noteWarning.show(message: "メモが未保存です。メモボードで確認してください",
                                   symbol: "exclamationmark.triangle", duration: 5)
        }
        state.onConfigChanged = { [weak self] oldCfg, newCfg in
            guard let self else { return }
            let changes = ConfigChanges(oldCfg, newCfg)
            if !self.state.isStaging && changes.input {
                self.state.inputEngine.update(config: newCfg)
            }
            if changes.launcher {
                self.state.updateLauncherConfig(newCfg.launcher, from: oldCfg.launcher)
            }
            if changes.forceTouch {
                self.state.forceTouchMonitor.update(config: newCfg.forceTouch)
            }
            if changes.menuBar {
                self.applyMenuBarMode()
                self.state.updateSamplingCadence()
            }
        }
        state.onStatusVisualsChanged = { [weak self] in
            guard let self else { return }
            self.updateStatusItemAppearance()
            if self.popover.isShown {
                self.updatePopoverData()
            }
        }
        state.onRequestOpenSettings = { [weak self] tab in
            self?.openSettingsWindow(tab: tab)
        }

        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateStatusItemAppearance() }
        }

        // Explicitly register Apple Event handler for Reopen (`rapp`) so Alfred ALWAYS wakes the menu window
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleReopenAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEReopenApplication)
        )

        applyMenuBarMode()
        state.startServices()
        // 履歴は起動直後に読み込むものと遅れて読み込むものがあるため、少し待ってから知らせる。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            self.state.refreshRecoveryNotice()
            guard self.state.recoveryNotice != nil else { return }
            self.noteWarning.show(message: "読み込めないデータを退避しました。設定の概要で確認できます",
                                  symbol: "exclamationmark.triangle", duration: 5)
        }

        // Open menu window on direct launch (e.g. from Alfred or Finder), but stay in the background
        // when started as a login item or with --background.
        if !launchedAsLoginItem && !CommandLine.arguments.contains("--background") {
            openSettingsWindow(tab: state.isStaging ? .launcher : .dashboard)
        }
    }

    static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    @objc private func handleReopenAppleEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        openSettingsWindow(tab: nil)
    }

    /// Invoked when the user selects Facet in Alfred (or double-clicks the .app bundle) while already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow(tab: nil)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        state.noteStore.flush()
        if state.noteStore.saveFailed {
            let alert = NSAlert()
            alert.messageText = "未保存のメモがあります"
            alert.informativeText = "メモボードで原因を確認し、保存し直してください。"
            alert.addButton(withTitle: "終了を取り消す")
            alert.addButton(withTitle: "変更を破棄して終了")
            if alert.runModal() == .alertFirstButtonReturn {
                state.openNotesBoard()
                return .terminateCancel
            }
        }
        isTerminating = true
        Task {
            await state.shutdownServices()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Menu Bar 3 Modes (Hidden / Single Icon / Expanded)
    private func applyMenuBarMode() {
        // Keep the same NSStatusItem alive and toggle `isVisible` instead of calling `removeStatusItem`.
        // That way macOS preserves the exact user-dragged `NSStatusItem Preferred Position` across hide/show and relaunches!
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = state.isStaging ? "FacetStagingStatusItem" : "FacetMainStatusItem"
            if let button = item.button {
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            statusItem = item
        }

        guard let item = statusItem else { return }
        switch state.config.menuBarMode {
        case .hidden:
            popover.performClose(nil)
            item.isVisible = false
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
        case .singleIcon, .expanded:
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
            item.isVisible = true
            updateStatusItemAppearance()
        }
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let antiSleepActive = state.antiSleepState.isActive

        switch state.config.menuBarMode {
        case .hidden:
            break
        case .singleIcon:
            guard lastSingleIconAntiSleep != antiSleepActive else { return }
            lastSingleIconAntiSleep = antiSleepActive
            button.image = MenuBarRenderer.consoleIcon(antiSleepActive: antiSleepActive)
        case .expanded:
            let snap = state.telemetry.snapshot
            let matched = button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
            let isDarkBar = (matched == .darkAqua || matched == .vibrantDark)
            let key = MenuBarRenderer.expandedRenderKey(
                snapshot: snap,
                antiSleepActive: antiSleepActive,
                isDarkMenuBar: isDarkBar
            )
            guard key != lastExpandedKey else { return }
            lastExpandedKey = key
            button.image = MenuBarRenderer.expandedImage(
                snapshot: snap,
                antiSleepActive: antiSleepActive,
                isDarkMenuBar: isDarkBar
            )
        }
    }

    // MARK: - Click Popover (MenuPup-style)
    private func setupPopover() {
        let controller = NSViewController()
        controller.view = dashboardView
        popover.contentViewController = controller
        dashboardView.installSoundCard(state: state)
        dashboardView.onSizeChange = { [weak self] in
            guard let self else { return }
            // 開閉の途中の高さが続けて届くので、NSPopover 側のアニメーションは重ねない。
            let animates = self.popover.animates
            self.popover.animates = false
            self.popover.contentSize = self.dashboardView.size
            self.popover.animates = animates
        }
        popover.contentSize = dashboardView.size
        popover.behavior = .transient
        popover.delegate = self

        dashboardView.onSettings = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettingsWindow(tab: nil)
        }
        dashboardView.onOpenPerformance = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettingsWindow(tab: .performance)
        }
        dashboardView.onOpenBattery = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettingsWindow(tab: .battery)
        }
        dashboardView.onToggleAntiSleep = { [weak self] in
            self?.state.toggleAntiSleep()
        }
        dashboardView.onOpenDrawerSettings = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettingsWindow(tab: .menuBar)
        }
    }

    private func updatePopoverData() {
        dashboardView.update(
            snapshot: state.telemetry.snapshot,
            filledBuckets: state.telemetry.filledBatteryBuckets,
            screenOnHours: state.telemetry.screenOnHours,
            slopeStats: state.analytics.batterySlopeStats
        )
        dashboardView.updateControls(
            antiSleepOn: state.antiSleepState.isActive,
            storedIconCount: state.drawer.hiddenIDs.count
        )
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(relativeTo: sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(anchor: sender)
        } else {
            togglePopover(relativeTo: sender)
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            updatePopoverData()
            state.sound.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // Make ONLY the popover window key — do NOT call activateAllWindows,
            // otherwise a background settingsWindow would unexpectedly jump to the front!
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func addSoundMenu(to menu: NSMenu) {
        let sound = state.config.sound
        guard sound.enabled else { return }
        let submenu = NSMenu()
        func add(_ title: String, _ action: Selector, checked: Bool = false, id: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
            item.representedObject = id
            submenu.addItem(item)
        }
        add("イコライザ", #selector(menuToggleEqualizer), checked: sound.eqEnabled)
        submenu.addItem(.separator())
        for preset in sound.presets {
            add(preset.name, #selector(menuSelectPreset(_:)),
                checked: sound.eqEnabled && !sound.hasUnsavedGains && sound.selectedPresetID == preset.id, id: preset.id)
        }
        submenu.addItem(.separator())
        add("すべて元の音に戻す", #selector(menuResetSound))
        let root = NSMenuItem(title: "サウンド", action: nil, keyEquivalent: "")
        root.submenu = submenu
        menu.addItem(root)
    }

    @objc private func menuToggleEqualizer() { state.config.sound.eqEnabled.toggle() }

    @objc private func menuSelectPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let preset = state.config.sound.preset(id: id) else { return }
        state.selectPreset(preset)
    }

    @objc private func menuResetSound() { state.resetSound() }

    private func showContextMenu(anchor: NSStatusBarButton) {
        let menu = NSMenu()
        let launcherItem = NSMenuItem(
            title: "ランチャーを開く（\(state.config.launcher.hotkey.label)）",
            action: #selector(menuToggleLauncher),
            keyEquivalent: ""
        )
        launcherItem.target = self
        menu.addItem(launcherItem)

        let clipboardItem = NSMenuItem(
            title: "クリップボード履歴を開く",
            action: #selector(menuOpenClipboard),
            keyEquivalent: ""
        )
        clipboardItem.target = self
        menu.addItem(clipboardItem)

        let notesItem = NSMenuItem(
            title: "メモボードを開く",
            action: #selector(menuOpenNotesBoard),
            keyEquivalent: ""
        )
        notesItem.target = self
        menu.addItem(notesItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "メニュー・設定を開く…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let sleepTitle = state.antiSleepState.isActive ? "スリープ防止をOFFにする" : "スリープ防止をONにする"
        let sleepItem = NSMenuItem(title: sleepTitle, action: #selector(menuToggleAntiSleep), keyEquivalent: "")
        sleepItem.target = self
        menu.addItem(sleepItem)

        addSoundMenu(to: menu)

        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for mode in MenuBarMode.allCases {
            let mi = NSMenuItem(title: mode.label, action: #selector(menuSelectBarMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = mode.rawValue
            mi.state = (state.config.menuBarMode == mode) ? .on : .off
            modeMenu.addItem(mi)
        }
        let modeRoot = NSMenuItem(title: "アイコン表示モード", action: nil, keyEquivalent: "")
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Facet を終了", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        anchor.performClick(nil)
        statusItem?.menu = nil
    }

    // MARK: - Window-Scoped Shortcuts (Cmd+W to close, Cmd+Q to quit — ONLY when menu window is open)
    private func setupMainMenuAndShortcuts() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Facet")
        let quitItem = NSMenuItem(title: "Facet を終了", action: #selector(handleQuitShortcut(_:)), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "ファイル")
        let closeItem = NSMenuItem(title: "ウィンドウを閉じる", action: #selector(handleCloseWindowShortcut(_:)), keyEquivalent: "w")
        closeItem.target = self
        fileMenu.addItem(closeItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Standard Edit menu ensures Cmd+C / V / X / A / Z work reliably across all TextField & TextEditor views
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu

        // Local monitor guarantees Cmd+W / Cmd+Q work reliably in .accessory (LSUIElement) windows
        // and works identically in both EISUU and KANA input modes.
        localShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard self.state.capturingRuleID == nil else { return event }
            guard let targetWindow = event.window else { return event }

            let isSettings = self.isWindowOrSheet(targetWindow, of: self.settingsWindow)
            let isAuxiliary = self.state.isClosableAuxiliaryWindow(targetWindow)
            guard isSettings || isAuxiliary else { return event }

            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard mods == .command else { return event }

            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "w" || event.keyCode == 13 {
                if let parent = targetWindow.sheetParent {
                    parent.endSheet(targetWindow)
                } else {
                    targetWindow.performClose(nil)
                }
                return nil
            }
            if isSettings && (key == "q" || event.keyCode == 12) {
                NSApp.terminate(nil)
                return nil
            }
            return event
        }
    }

    private func isWindowOrSheet(_ candidate: NSWindow, of root: NSWindow?) -> Bool {
        guard let root, root.isVisible else { return false }
        return candidate === root || candidate.sheetParent === root
    }

    private var isSettingsWindowFocused: Bool {
        guard let keyWin = NSApp.keyWindow else { return false }
        return isWindowOrSheet(keyWin, of: settingsWindow)
    }

    @objc private func handleCloseWindowShortcut(_ sender: Any?) {
        guard let keyWin = NSApp.keyWindow else { return }
        let isClosable = isWindowOrSheet(keyWin, of: settingsWindow)
            || state.isClosableAuxiliaryWindow(keyWin)
        guard isClosable else { return }
        if let parent = keyWin.sheetParent {
            parent.endSheet(keyWin)
        } else {
            keyWin.performClose(nil)
        }
    }

    @objc private func handleQuitShortcut(_ sender: Any?) {
        guard isSettingsWindowFocused else { return }
        NSApp.terminate(nil)
    }

    @objc private func menuToggleLauncher() { state.toggleLauncher(mode: .all) }
    @objc private func menuOpenClipboard() { state.toggleLauncher(mode: .clipboard) }
    @objc private func menuOpenNotesBoard() { state.openNotesBoard() }
    @objc private func menuOpenSettings() { openSettingsWindow(tab: nil) }
    @objc private func menuToggleAntiSleep() { state.toggleAntiSleep() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
    @objc private func menuSelectBarMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = MenuBarMode(rawValue: raw) {
            state.config.menuBarMode = mode
        }
    }

    func popoverDidShow(_ notification: Notification) {
        state.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        state.setPopoverVisible(false)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            state.setSettingsWindowVisible(false)
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            state.setSettingsWindowVisible(false)
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === settingsWindow {
            state.setSettingsWindowVisible(win.isVisible && win.occlusionState.contains(.visible))
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === settingsWindow {
            let visible = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
            state.setSettingsWindowVisible(visible)
        }
    }

    // MARK: - Main Settings Window (Alfred & Popover target)
    func openSettingsWindow(tab: SettingsTab?) {
        if let tab { state.selectedTab = tab }
        state.refreshPermissionsAndEngines()
        state.refreshConflicts()
        if state.selectedTab == .menuBar || state.selectedTab == .dashboard {
            state.refreshDrawerList()
        }

        let win: NSWindow
        if let existing = settingsWindow {
            win = existing
        } else {
            let hosting = NSHostingController(rootView: MainSettingsView(state: state))
            let created = NSWindow(contentViewController: hosting)
            created.title = state.isStaging ? "Facet — Staging Preview" : "Facet"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.toolbarStyle = .unified
            created.isMovableByWindowBackground = false
            created.setContentSize(NSSize(width: 800, height: 640))
            created.minSize = NSSize(width: 720, height: 540)
            created.collectionBehavior.insert(.moveToActiveSpace)
            created.center()
            created.isReleasedWhenClosed = false
            created.delegate = self
            settingsWindow = created
            win = created
        }

        state.setSettingsWindowVisible(true)

        if win.isMiniaturized { win.deminiaturize(nil) }
        win.collectionBehavior.insert(.moveToActiveSpace)
        let originalLevel = win.level
        win.level = .floating
        NSApp.activate()
        NSRunningApplication.current.activate(options: .activateAllWindows)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)

        // Follow-up focus boost so dismissing a non-activating panel or launching from another app
        // never leaves the Settings window behind other active applications.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            NSApp.activate()
            NSRunningApplication.current.activate(options: .activateAllWindows)
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
            win.level = originalLevel
        }
    }
}
