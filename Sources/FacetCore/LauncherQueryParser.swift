import Foundation

// MARK: - Launcher Query Parsing

public enum LauncherSearchMode: Equatable, Sendable {
    case all
    case files
    case clipboard
    case note
    case terminal
}

public struct ParsedLauncherQuery: Equatable, Sendable {
    public let mode: LauncherSearchMode
    public let term: String
    public let explicitPrefix: Bool

    public init(mode: LauncherSearchMode, term: String, explicitPrefix: Bool) {
        self.mode = mode
        self.term = term
        self.explicitPrefix = explicitPrefix
    }

    /// Parses raw search input while respecting an explicit tab override.
    /// - Leading space `" "`, `"'"`, or `"f "` enters File Search mode (Alfred-style).
    /// - Leading `"cb "` or `"clip "` enters Clipboard History mode.
    /// - Leading `"<prefix> "` (default `"k "`, `"n "`, `"m "`, user-configurable) enters Quick Note mode.
    /// - Leading `"t "` enters Disposable Quick Terminal mode.
    public static func parse(
        _ raw: String,
        forcedMode: LauncherSearchMode? = nil,
        notePrefixes: [String] = NotesConfig.defaultQuickNotePrefixes
    ) -> ParsedLauncherQuery {
        if let forcedMode, forcedMode != .all {
            let trimmed = forcedMode == .terminal || forcedMode == .note
                ? raw
                : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedLauncherQuery(mode: forcedMode, term: trimmed, explicitPrefix: false)
        }

        if raw.hasPrefix(" ") {
            let rest = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        if raw.hasPrefix("'") {
            let rest = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("f ") {
            let rest = String(raw.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .files, term: rest, explicitPrefix: true)
        }
        if lower == "cb" || lower.hasPrefix("cb ") {
            let rest = lower == "cb" ? "" : String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .clipboard, term: rest, explicitPrefix: true)
        }
        if lower == "clip" || lower.hasPrefix("clip ") {
            let rest = lower == "clip" ? "" : String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return ParsedLauncherQuery(mode: .clipboard, term: rest, explicitPrefix: true)
        }
        if lower.hasPrefix("t ") {
            let rest = String(raw.dropFirst(2))
            return ParsedLauncherQuery(mode: .terminal, term: rest, explicitPrefix: true)
        }
        for prefix in notePrefixes {
            let token = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !token.isEmpty else { continue }
            let tokenLen = token.count
            if raw.count > tokenLen,
               raw.prefix(tokenLen).lowercased() == token {
                let afterPrefix = raw.dropFirst(tokenLen)
                if afterPrefix.first == " " {
                    let rest = String(afterPrefix.dropFirst())
                    return ParsedLauncherQuery(mode: .note, term: rest, explicitPrefix: true)
                }
            }
        }

        return ParsedLauncherQuery(
            mode: .all,
            term: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            explicitPrefix: false
        )
    }
}
