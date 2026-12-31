import AppKit
import FacetCore

extension LauncherViewModel {
    // MARK: - Disposable Quick Terminal Helpers

    func startTerminalSessionIfNeeded() {
        guard !isTerminalSessionActive else { return }
        isTerminalSessionActive = true
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let estCols = max(40, Int((terminalWidth - 28) / 7.8))
        let estRows = max(12, Int((terminalHeight - 74) / 17.0))
        terminalSession.start(cols: estCols, rows: estRows, isDark: isDark)
    }

    func stopTerminalSession() {
        if isTerminalSessionActive {
            isTerminalSessionActive = false
            terminalSession.terminate()
        }
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        clearTerminalCompletions()
    }

    func submitTerminalInput() {
        guard effectiveMode == .terminal else { return }
        clearTerminalCompletions()
        let raw = query
        if terminalSession.isCommandRunning {
            query = ""
            terminalSession.sendStdinLine(raw)
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = ""
        terminalHistoryIndex = nil
        terminalDraftBeforeHistory = ""
        terminalSession.executeCommand(raw)
    }

    func navigateTerminalHistory(delta: Int) {
        let history = terminalSession.commandHistory
        guard !history.isEmpty else { return }

        if delta < 0 { // Up (older)
            if let current = terminalHistoryIndex {
                let next = max(0, current - 1)
                terminalHistoryIndex = next
                query = history[next]
            } else {
                terminalDraftBeforeHistory = query
                let last = history.count - 1
                terminalHistoryIndex = last
                query = history[last]
            }
        } else if delta > 0 { // Down (newer)
            guard let current = terminalHistoryIndex else { return }
            if current + 1 < history.count {
                let next = current + 1
                terminalHistoryIndex = next
                query = history[next]
            } else {
                terminalHistoryIndex = nil
                query = terminalDraftBeforeHistory
            }
        }
    }

    func completeTerminalInput(reverse: Bool = false) {
        guard effectiveMode == .terminal, !terminalSession.isCommandRunning else { return }

        if !terminalCompletions.isEmpty {
            let count = terminalCompletions.count
            let delta = reverse ? -1 : 1
            let nextIdx = (terminalCompletionIndex + delta + count) % count
            terminalCompletionIndex = nextIdx
            applyCompletionSilently(terminalCompletions[nextIdx].replacement)
            return
        }

        let result = terminalSession.completions(for: query)
        guard !result.candidates.isEmpty else { return }

        if result.candidates.count == 1 {
            applyCompletionSilently(result.candidates[0].replacement)
            clearTerminalCompletions()
            return
        }

        terminalCompletions = result.candidates
        terminalCompletionIndex = 0
        if let common = result.commonInput, common != query {
            applyCompletionSilently(common)
        }
    }

    func applyTerminalCompletion(_ candidate: TerminalCompletionCandidate) {
        applyCompletionSilently(candidate.replacement)
        clearTerminalCompletions()
    }

    func clearTerminalCompletions() {
        if !terminalCompletions.isEmpty {
            terminalCompletions = []
            terminalCompletionIndex = 0
        }
    }

    private func applyCompletionSilently(_ text: String) {
        isApplyingCompletion = true
        query = text
        isApplyingCompletion = false
    }
}
