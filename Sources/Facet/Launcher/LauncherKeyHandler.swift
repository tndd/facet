import AppKit
import FacetCore

/// IME-safe local keyboard & modifier monitor for the floating launcher panel.
@MainActor
final class LauncherKeyHandler {
    private let viewModel: LauncherViewModel
    private let onHide: () -> Void
    private let onSaveQuickNote: (String, NoteColor) -> Bool

    private var keyMonitor: Any?
    private var flagsMonitor: Any?

    init(
        viewModel: LauncherViewModel,
        onHide: @escaping () -> Void,
        onSaveQuickNote: @escaping (String, NoteColor) -> Bool
    ) {
        self.viewModel = viewModel
        self.onHide = onHide
        self.onSaveQuickNote = onSaveQuickNote
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
    }

    func install(for panel: NSPanel) {
        remove()
        viewModel.isCommandHeld = NSEvent.modifierFlags.contains(.command)

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible else { return event }
            let cmdHeld = event.modifierFlags.contains(.command)
            if self.viewModel.isCommandHeld != cmdHeld {
                self.viewModel.isCommandHeld = cmdHeld
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible else { return event }
            guard event.window === panel else { return event }
            return self.handleKeyDown(event, in: panel)
        }
    }

    func remove() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        viewModel.isCommandHeld = false
    }

    func handleKeyDown(_ event: NSEvent, in panel: NSPanel) -> NSEvent? {
        // In fullscreen TUI mode (vim / less / top / etc.), let TerminalScreenNSView receive every key directly.
        if viewModel.effectiveMode == .terminal && viewModel.terminalSession.isFullscreenTerminalActive {
            return event
        }

        // CRITICAL for Japanese IME: while marked text (未確定変換) exists, let IME handle all keys!
        if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

        if viewModel.effectiveMode == .terminal {
            return handleTerminalBlockKeyDown(event, mods: mods, in: panel)
        }

        let isNoteMode = viewModel.effectiveMode == .note

        switch event.keyCode {
        case 53: // Esc -> hide launcher when query is empty, otherwise clear query (all modes)
            if viewModel.query.isEmpty {
                onHide()
            } else {
                viewModel.query = ""
            }
            return nil

        case 125: // Down Arrow (let multiline note editor navigate lines naturally)
            if !isNoteMode && mods.isEmpty {
                viewModel.moveSelection(delta: 1)
                return nil
            }

        case 126: // Up Arrow (let multiline note editor navigate lines naturally)
            if !isNoteMode && mods.isEmpty {
                viewModel.moveSelection(delta: -1)
                return nil
            }

        case 48: // Tab -> cycle All / Clipboard (ignored in note mode to protect draft text)
            if mods.isEmpty {
                if !isNoteMode {
                    viewModel.cycleTab()
                }
                return nil
            }

        case 36, 76: // Return / Keypad Enter
            if isNoteMode {
                if mods == .command || mods == .shift {
                    if let textView = panel.firstResponder as? NSTextView {
                        textView.insertText("\n", replacementRange: textView.selectedRange())
                    } else {
                        viewModel.query.append("\n")
                    }
                    return nil
                } else if mods.isEmpty {
                    let body = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        guard onSaveQuickNote(body, viewModel.quickNoteColor) else { NSSound.beep(); return nil }
                    }
                    onHide()
                    return nil
                }
                return nil
            }
            if mods.isEmpty {
                viewModel.activateSelected(alternate: false)
                return nil
            } else if mods == .command {
                viewModel.activateSelected(alternate: true)
                return nil
            }

        case 51: // Delete / Backspace
            if mods == .command && viewModel.effectiveMode == .clipboard {
                viewModel.deleteSelectedClipboardEntry()
                return nil
            }
            if mods.isEmpty && viewModel.effectiveMode != .all && viewModel.query.isEmpty {
                viewModel.returnToAllMode()
                return nil
            }

        case 45: // Ctrl+N -> down
            if !isNoteMode && mods == .control {
                viewModel.moveSelection(delta: 1)
                return nil
            }

        case 35: // Ctrl+P -> up
            if !isNoteMode && mods == .control {
                viewModel.moveSelection(delta: -1)
                return nil
            }

        default:
            // Cmd+1 .. Cmd+9 quick launch (disabled in note mode)
            if !isNoteMode && mods == .command, let digit = Self.digitIndex(for: event.keyCode) {
                viewModel.activate(index: digit, alternate: false)
                return nil
            }
        }

        return event
    }

    private func handleTerminalBlockKeyDown(_ event: NSEvent, mods: NSEvent.ModifierFlags, in panel: NSPanel) -> NSEvent? {
        switch event.keyCode {
        case 53: // Esc -> hide launcher when input line is empty; dismiss completions or clear input otherwise
            if viewModel.query.isEmpty {
                onHide()
            } else if !viewModel.terminalCompletions.isEmpty {
                viewModel.clearTerminalCompletions()
            } else {
                viewModel.query = ""
            }
            return nil

        case 51: // Delete / Backspace
            if mods.isEmpty && viewModel.query.isEmpty && !viewModel.terminalSession.isCommandRunning {
                viewModel.returnToAllMode()
                return nil
            }

        case 36, 76: // Return / Keypad Enter
            if mods == .shift || mods == .command {
                if let textView = panel.firstResponder as? NSTextView {
                    textView.insertText("\n", replacementRange: textView.selectedRange())
                } else {
                    viewModel.query.append("\n")
                }
                return nil
            } else if mods.isEmpty {
                viewModel.submitTerminalInput()
                return nil
            }
            return nil

        case 126: // Up Arrow -> history previous (single-line input only)
            if mods.isEmpty && !viewModel.query.contains("\n") && !viewModel.terminalSession.isCommandRunning {
                viewModel.navigateTerminalHistory(delta: -1)
                moveCursorToEnd(in: panel)
                return nil
            }

        case 125: // Down Arrow -> history next (single-line input only)
            if mods.isEmpty && !viewModel.query.contains("\n") && !viewModel.terminalSession.isCommandRunning {
                viewModel.navigateTerminalHistory(delta: 1)
                moveCursorToEnd(in: panel)
                return nil
            }

        case 48: // Tab / Shift+Tab -> command & path completion
            if mods.isEmpty || mods == .shift {
                viewModel.completeTerminalInput(reverse: mods == .shift)
                moveCursorToEnd(in: panel)
                return nil
            }

        case 8: // Ctrl+C -> interrupt running command or clear input
            if mods == .control {
                if viewModel.terminalSession.isCommandRunning {
                    viewModel.terminalSession.interrupt()
                } else {
                    viewModel.query = ""
                }
                return nil
            }

        case 2: // Ctrl+D -> EOF for running process, or exit on empty idle line
            if mods == .control {
                if viewModel.terminalSession.isCommandRunning {
                    viewModel.terminalSession.sendControl(0x04)
                } else if viewModel.query.isEmpty {
                    viewModel.returnToAllMode()
                }
                return nil
            }

        case 37: // Ctrl+L -> clear blocks
            if mods == .control {
                viewModel.terminalSession.clearBlocks()
                return nil
            }

        case 40: // Cmd+K -> clear blocks
            if mods == .command {
                viewModel.terminalSession.clearBlocks()
                return nil
            }

        default:
            break
        }

        return event
    }

    private func moveCursorToEnd(in panel: NSPanel) {
        DispatchQueue.main.async {
            if let textView = panel.firstResponder as? NSTextView {
                let end = (textView.string as NSString).length
                textView.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    private static func digitIndex(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 0 // 1
        case 19: return 1 // 2
        case 20: return 2 // 3
        case 21: return 3 // 4
        case 23: return 4 // 5
        case 22: return 5 // 6
        case 26: return 6 // 7
        case 28: return 7 // 8
        case 25: return 8 // 9
        default: return nil
        }
    }
}
