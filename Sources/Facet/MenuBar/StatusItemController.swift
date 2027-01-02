import AppKit
import FacetCore

/// メニューバーのアイコンと、クリックで開くポップオーバー。
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let state: AppState
    private let onOpenSettings: (SettingsTab?) -> Void
    private let contextMenu: StatusItemMenu
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let dashboardView = DashboardPopoverView()
    private var appearanceObservation: NSKeyValueObservation?
    private var lastExpandedKey: MenuBarRenderer.ExpandedRenderKey?
    private var lastSingleIconAntiSleep: Bool?

    init(state: AppState, onOpenSettings: @escaping (SettingsTab?) -> Void) {
        self.state = state
        self.onOpenSettings = onOpenSettings
        contextMenu = StatusItemMenu(state: state, onOpenSettings: { onOpenSettings(nil) })
        super.init()
        setupPopover()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateAppearance() }
        }
    }

    /// 計測値やスリープ防止の状態が変わったときに、表示中の部分を更新する。
    func refresh() {
        updateAppearance()
        if popover.isShown {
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
            popover.performClose(nil)
            item.isVisible = false
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
        case .singleIcon, .expanded:
            lastExpandedKey = nil
            lastSingleIconAntiSleep = nil
            item.isVisible = true
            updateAppearance()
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
            self?.onOpenSettings(nil)
        }
        dashboardView.onOpenPerformance = { [weak self] in
            self?.popover.performClose(nil)
            self?.onOpenSettings(.performance)
        }
        dashboardView.onOpenBattery = { [weak self] in
            self?.popover.performClose(nil)
            self?.onOpenSettings(.battery)
        }
        dashboardView.onToggleAntiSleep = { [weak self] in
            self?.state.toggleAntiSleep()
        }
        dashboardView.onOpenDrawer = { [weak self] in self?.openShelf() }
    }

    private func openShelf() {
        guard !state.isStaging,
              let button = statusItem?.button, let window = button.window, let screen = window.screen else {
            popover.performClose(nil)
            onOpenSettings(.menuBar)
            return
        }
        var source: (frame: NSRect, image: NSImage?)?
        if let popoverWindow = dashboardView.window {
            let bounds = dashboardView.bounds
            let image = dashboardView.bitmapImageRepForCachingDisplay(in: bounds).map { rep -> NSImage in
                dashboardView.cacheDisplay(in: bounds, to: rep)
                let image = NSImage(size: bounds.size)
                image.addRepresentation(rep)
                return image
            }
            source = (popoverWindow.convertToScreen(dashboardView.convert(bounds, to: nil)), image)
        }
        // 同じ場所から二段目へ変形させるため、ポップオーバー自体の閉じる動きは付けない。
        popover.animates = false
        popover.performClose(nil)
        popover.animates = true
        state.shelf.open(under: window.frame, on: screen, from: source)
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
            togglePopover(relativeTo: sender)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            statusItem?.menu = contextMenu.makeMenu()
            sender.performClick(nil)
            statusItem?.menu = nil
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

    func popoverDidShow(_ notification: Notification) {
        state.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        state.setPopoverVisible(false)
    }
}
