import AppKit
import FacetCore

/// メニューバーのアイコンと、クリックで開く画面。
@MainActor
final class StatusItemController: NSObject {
    private let state: AppState
    private let onOpenSettings: (SettingsTab?) -> Void
    private let contextMenu: StatusItemMenu
    private var statusItem: NSStatusItem?
    private var isDashboardVisible = false
    private let dashboardView = DashboardPopoverView()
    private var appearanceObservation: NSKeyValueObservation?
    private var lastExpandedKey: MenuBarRenderer.ExpandedRenderKey?
    private var lastSingleIconAntiSleep: Bool?

    init(state: AppState, onOpenSettings: @escaping (SettingsTab?) -> Void) {
        self.state = state
        self.onOpenSettings = onOpenSettings
        contextMenu = StatusItemMenu(state: state, onOpenSettings: { onOpenSettings(nil) })
        super.init()
        setupDashboard()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateAppearance() }
        }
    }

    /// 計測値やスリープ防止の状態が変わったときに、表示中の部分を更新する。
    func refresh() {
        updateAppearance()
        if isDashboardVisible {
            updatePopoverData()
        }
    }

    // MARK: - Menu Bar 3 Modes (Hidden / Single Icon / Expanded)
    func applyMode() {
        // Keep the same NSStatusItem alive and toggle `isVisible` instead of calling `removeStatusItem`.
        // That way macOS preserves the exact user-dragged `NSStatusItem Preferred Position` across hide/show and relaunches!
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = state.isStaging ? "FacetStagingStatusItem" : "FacetMainStatusItem"
            if let button = item.button {
                button.target = self
                _ = StatusItemPressView(button: button)
                // 長く閉じていたときは、クリックを待たずポインタが入った時点で再描画する。
                button.addTrackingArea(NSTrackingArea(
                    rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                    owner: self, userInfo: nil
                ))
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            statusItem = item
            state.shelf.engine.ownIcon = { [weak item] in
                guard let item, item.isVisible, let number = item.button?.window?.windowNumber, number > 0 else { return nil }
                return CGWindowID(number)
            }
        }

        guard let item = statusItem else { return }
        switch state.config.menuBarMode {
        case .hidden:
            state.shelf.close()
            item.isVisible = false
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
        case .singleIcon, .expanded:
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
            item.isVisible = true
            updateAppearance()
            // アイコンの配置が確定する次のイベントループで初回描画を済ませる。
            DispatchQueue.main.async { [weak self] in self?.prewarmDashboard() }
        }
    }

    private func updateAppearance() {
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
    private func setupDashboard() {
        dashboardView.installSoundCard(state: state)
        dashboardView.onSizeChange = { [weak self] in
            guard let self else { return }
            self.state.shelf.resizeDashboard(self.dashboardView.size)
        }
        state.shelf.dashboard = dashboardView
        state.shelf.resizeDashboard(dashboardView.size)
        state.shelf.onDashboardVisible = { [weak self] visible in
            self?.isDashboardVisible = visible
            self?.state.setPopoverVisible(visible)
        }

        dashboardView.onSettings = { [weak self] in
            self?.state.shelf.close()
            self?.onOpenSettings(nil)
        }
        dashboardView.onOpenPerformance = { [weak self] in
            self?.state.shelf.close()
            self?.onOpenSettings(.performance)
        }
        dashboardView.onOpenBattery = { [weak self] in
            self?.state.shelf.close()
            self?.onOpenSettings(.battery)
        }
        dashboardView.onToggleAntiSleep = { [weak self] in
            self?.state.toggleAntiSleep()
        }
        dashboardView.onOpenDrawer = { [weak self] in self?.openShelf() }
    }

    private func openShelf() {
        guard !state.isStaging else {
            state.shelf.close()
            onOpenSettings(.menuBar)
            return
        }
        state.shelf.openShelf()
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
            storedIconCount: state.shelf.storedCount
        )
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if state.shelf.isOpen {
            state.shelf.close()
            return
        }
        guard let event = NSApp.currentEvent else {
            openDashboard(under: sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            statusItem?.menu = contextMenu.makeMenu()
            sender.performClick(nil)
            statusItem?.menu = nil
        } else {
            openDashboard(under: sender)
        }
    }

    @objc private func mouseEntered(with event: NSEvent) {
        prewarmDashboard()
    }

    @objc private func mouseExited(with event: NSEvent) {}

    private func prewarmDashboard() {
        guard state.shelf.canPrewarmDashboard, statusItem?.isVisible == true,
              let window = statusItem?.button?.window, let screen = window.screen else { return }
        updatePopoverData()
        state.shelf.prewarm(under: window.frame, on: screen)
    }

    private func openDashboard(under button: NSStatusBarButton) {
        guard let window = button.window, let screen = window.screen else { return }
        updatePopoverData()
        state.sound.dashboardWillOpen()
        state.shelf.openDashboard(under: window.frame, on: screen, preparesShelf: !state.isStaging)
    }
}
