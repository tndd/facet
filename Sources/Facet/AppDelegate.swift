import AppKit
import FacetCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private lazy var settingsWindow = SettingsWindowController(state: state)
    private lazy var mainMenu = MainMenuController(state: state, settings: settingsWindow)
    private lazy var statusItem = StatusItemController(state: state) { [weak self] tab in
        self?.settingsWindow.show(tab: tab)
    }
    private let noteWarning = LauncherToast()
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 起動時の Apple Event はこの通知の処理中だけ参照できる。
        let launchedAsLoginItem = Self.isLoginItemLaunch(NSAppleEventManager.shared().currentAppleEvent)
        NSApp.setActivationPolicy(.accessory)
        mainMenu.install()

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
                self.statusItem.applyMode()
                self.state.updateSamplingCadence()
            }
        }
        state.onStatusVisualsChanged = { [weak self] in
            self?.statusItem.refresh()
        }
        state.onRequestOpenSettings = { [weak self] tab in
            self?.settingsWindow.show(tab: tab)
        }

        // Explicitly register Apple Event handler for Reopen (`rapp`) so Alfred ALWAYS wakes the menu window
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleReopenAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEReopenApplication)
        )

        statusItem.applyMode()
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
            settingsWindow.show(tab: state.isStaging ? .launcher : .dashboard)
        }
    }

    static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    @objc private func handleReopenAppleEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        settingsWindow.show(tab: nil)
    }

    /// Invoked when the user selects Facet in Alfred (or double-clicks the .app bundle) while already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show(tab: nil)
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
}
