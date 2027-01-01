import AppKit
import SwiftUI

/// 設定ウィンドウ。最初に開いたときに作り、見えているかどうかを `AppState` へ伝える。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let state: AppState
    private var window: NSWindow?

    init(state: AppState) {
        self.state = state
    }

    /// 表示中の設定ウィンドウか、そのシートか。
    func owns(_ candidate: NSWindow) -> Bool {
        guard let window, window.isVisible else { return false }
        return candidate === window || candidate.sheetParent === window
    }

    func show(tab: SettingsTab?) {
        if let tab { state.selectedTab = tab }
        state.refreshPermissionsAndEngines()
        state.refreshConflicts()
        if state.selectedTab == .menuBar || state.selectedTab == .dashboard {
            state.refreshDrawerList()
        }

        let win: NSWindow
        if let existing = window {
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
            window = created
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

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === window {
            state.setSettingsWindowVisible(false)
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if (notification.object as? NSWindow) === window {
            state.setSettingsWindowVisible(false)
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === window {
            state.setSettingsWindowVisible(win.isVisible && win.occlusionState.contains(.visible))
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === window {
            let visible = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
            state.setSettingsWindowVisible(visible)
        }
    }
}
