import AppKit

/// アプリのメニューと、Facet のウィンドウを開いている間だけ効くショートカット。
@MainActor
final class MainMenuController: NSObject {
    private let state: AppState
    private let settings: SettingsWindowController
    private var localShortcutMonitor: Any?

    init(state: AppState, settings: SettingsWindowController) {
        self.state = state
        self.settings = settings
    }

    // MARK: - Window-Scoped Shortcuts (Cmd+W to close, Cmd+Q to quit — ONLY when menu window is open)
    func install() {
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

            let isSettings = self.settings.owns(targetWindow)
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

    private var isSettingsWindowFocused: Bool {
        guard let keyWin = NSApp.keyWindow else { return false }
        return settings.owns(keyWin)
    }

    @objc private func handleCloseWindowShortcut(_ sender: Any?) {
        guard let keyWin = NSApp.keyWindow else { return }
        let isClosable = settings.owns(keyWin)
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
}
