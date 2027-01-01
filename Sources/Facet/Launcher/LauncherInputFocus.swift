import AppKit

/// ランチャーの入力欄（全画面のターミナル表示中は端末）へキー入力を向ける。
@MainActor
enum LauncherInputFocus {
    static func focusTextField(in panel: NSPanel) {
        if let textField = firstSubview(NSTextField.self, in: panel.contentView, where: { $0.isEditable }) {
            panel.makeFirstResponder(textField)
        }
    }

    static func restore(in panel: NSPanel, viewModel: LauncherViewModel) {
        if viewModel.effectiveMode == .terminal && viewModel.terminalSession.isFullscreenTerminalActive {
            if let screenView = firstSubview(TerminalScreenNSView.self, in: panel.contentView) {
                panel.makeFirstResponder(screenView)
            }
            return
        }
        if let textField = firstSubview(NSTextField.self, in: panel.contentView, where: { $0.isEditable }) {
            panel.makeFirstResponder(textField)
            // Ensure AppKit's live field editor drops any stripped mode prefix (" ", "f ", "'", "k ", "cb ", "t ").
            let expected = viewModel.query
            if textField.stringValue != expected {
                textField.stringValue = expected
            }
            if let editor = textField.currentEditor() {
                if editor.string != expected {
                    editor.string = expected
                }
                let end = (editor.string as NSString).length
                editor.selectedRange = NSRange(location: end, length: 0)
            }
        } else if let textView = firstSubview(NSTextView.self, in: panel.contentView, where: { $0.isEditable }) {
            panel.makeFirstResponder(textView)
            let expected = viewModel.query
            if textView.string != expected {
                textView.string = expected
            }
            let end = (textView.string as NSString).length
            textView.selectedRange = NSRange(location: end, length: 0)
        }
    }

    private static func firstSubview<V: NSView>(_ type: V.Type, in view: NSView?, where matches: (V) -> Bool = { _ in true }) -> V? {
        guard let view else { return nil }
        if let found = view as? V, matches(found) { return found }
        for sub in view.subviews {
            if let found = firstSubview(type, in: sub, where: matches) { return found }
        }
        return nil
    }
}
