import AppKit
import FacetCore

/// メニューバーのアイコンを右クリックしたときのメニュー。
@MainActor
final class StatusItemMenu: NSObject {
    private let state: AppState
    private let onOpenSettings: () -> Void

    init(state: AppState, onOpenSettings: @escaping () -> Void) {
        self.state = state
        self.onOpenSettings = onOpenSettings
    }

    func makeMenu() -> NSMenu {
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

        return menu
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

    @objc private func menuToggleLauncher() { state.toggleLauncher(mode: .all) }
    @objc private func menuOpenClipboard() { state.toggleLauncher(mode: .clipboard) }
    @objc private func menuOpenNotesBoard() { state.openNotesBoard() }
    @objc private func menuOpenSettings() { onOpenSettings() }
    @objc private func menuToggleAntiSleep() { state.toggleAntiSleep() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
    @objc private func menuSelectBarMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = MenuBarMode(rawValue: raw) {
            state.config.menuBarMode = mode
        }
    }
}
