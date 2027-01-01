import AppKit
import FacetCore

/// キー割当の追加・編集・キーの読み取り。
extension AppState {
    func startKeyCapture(for ruleID: UUID) {
        cancelKeyCapture()
        capturingRuleID = ruleID
        keyCapture.start { [weak self] code in
            guard let self else { return }
            if let idx = config.keyBindings.firstIndex(where: { $0.id == ruleID }) {
                config.keyBindings[idx].keyCode = code
                config.keyBindings[idx].keyLabel = AppConfig.keyName(for: code)
            }
            capturingRuleID = nil
        }
    }

    func cancelKeyCapture() {
        capturingRuleID = nil
        keyCapture.cancel()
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
}
