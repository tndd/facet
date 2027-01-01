import AppKit

/// Borderless floating NSPanel that can accept key focus cleanly (including full Japanese IME support).
final class LauncherPanel: NSPanel {
    var onOpenSettingsShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers
        if mods == .command && (event.keyCode == 43 || chars == ",") {
            onOpenSettingsShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    convenience init(contentViewController: NSViewController, size: NSSize) {
        self.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        becomesKeyOnlyIfNeeded = false
        self.contentViewController = contentViewController
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
    }
}
