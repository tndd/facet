import Foundation

// MARK: - Terminal Events & Snapshot

public enum TerminalEmulatorEvent: Equatable, Sendable {
    case shellReady
    case commandStarted
    case commandFinished(exitCode: Int)
    case cwdChanged(String)
    case pathChanged(String)
    case aliasesUpdated([String])
    case titleChanged(String)
    case alternateScreenChanged(Bool)
    case deviceResponse(String)
}

// MARK: - Command Formatting & Shell Completion Token Helpers

public enum TerminalCommandFormatter {
    /// bracketed paste で送る文字列。本文の ESC を残すと終端シーケンスを偽装して
    /// 貼り付けの外へ抜け、そのままコマンドが実行されるため取り除く。
    public static func bracketedPaste(_ text: String) -> String {
        "\u{1B}[200~" + text.replacingOccurrences(of: "\u{1B}", with: "") + "\u{1B}[201~"
    }

    /// Formats a command string for PTY submission.
    /// Single-line commands are sent directly; multi-line commands (entered via `Shift+Enter`)
    /// are wrapped in a current-shell `{ ... }` group so `preexec`/`precmd` (`OSC 633;C`/`D`)
    /// fire once for the entire block while preserving `cd`, exports, aliases, and heredocs.
    public static func payload(for rawCommand: String) -> String {
        let normalized = rawCommand.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var trimmedEnd = normalized
        while trimmedEnd.last == "\n" {
            trimmedEnd.removeLast()
        }
        guard trimmedEnd.contains("\n") else {
            return trimmedEnd + "\n"
        }
        return "{\n" + trimmedEnd + "\n}\n"
    }
}

public enum TerminalCompletionHelper {
    /// Finds the start index of the active completion token and whether it is in command position.
    /// Respects backslash-escaped spaces (e.g. `cd Application\ Sup`) so path completion continues seamlessly.
    public static func parseActiveToken(in input: String) -> (tokenStart: String.Index, isCommandPosition: Bool) {
        var tokenStart = input.startIndex
        var idx = input.startIndex
        var escaped = false

        while idx < input.endIndex {
            let ch = input[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == " " || ch == "\t" {
                tokenStart = input.index(after: idx)
            }
            idx = input.index(after: idx)
        }

        if tokenStart == input.startIndex {
            return (tokenStart, true)
        }

        let before = input[..<tokenStart].trimmingCharacters(in: .whitespaces)
        let isCommandPos = before.isEmpty
            || before.hasSuffix("|")
            || before.hasSuffix("&&")
            || before.hasSuffix("||")
            || before.hasSuffix(";")
        return (tokenStart, isCommandPos)
    }

    /// Removes shell backslash escapes from a path token before filesystem lookup.
    public static func unescapeShellPath(_ token: String) -> String {
        var out = ""
        out.reserveCapacity(token.count)
        var escaped = false
        for ch in token {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        if escaped {
            out.append("\\")
        }
        return out
    }

    /// Escapes spaces and shell metacharacters in a completed path component while preserving `/` and leading `~`.
    public static func escapeShellPath(_ path: String) -> String {
        var out = ""
        out.reserveCapacity(path.count + 4)
        let special: Set<Character> = [
            " ", "\t", "\\", "\"", "'", "(", ")", "[", "]", "{", "}",
            "&", ";", "$", "*", "?", "<", ">", "|", "`", "#", "!"
        ]
        for ch in path {
            if special.contains(ch) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }
}

public struct TerminalScreenSnapshot: Equatable, Sendable {
    public let cols: Int
    public let rows: Int
    public let grid: [[TerminalCell]]
    public let cursorRow: Int
    public let cursorCol: Int
    public let cursorVisible: Bool
    public let isAlternateScreen: Bool
    public let applicationCursorKeys: Bool
    public let bracketedPasteMode: Bool
}
