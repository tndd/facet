import Foundation

public struct TerminalCompletionCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let replacement: String
    public let isDirectory: Bool
    public let isCommand: Bool
}

/// クイックターミナルの Tab 補完と Git ブランチ表示に使う、状態を持たない処理。
public enum TerminalCompleter {
    public static let shellBuiltins: [String] = [
        "alias", "bg", "cd", "clear", "echo", "eval", "exec", "exit", "export",
        "false", "fg", "history", "jobs", "kill", "open", "pwd", "set", "setopt",
        "source", "true", "type", "unalias", "unset", "unsetopt", "which"
    ]

    private final class PathExecutablesCache: @unchecked Sendable {
        static let shared = PathExecutablesCache()
        private static let ttlSeconds: TimeInterval = 60.0
        private let lock = NSLock()
        private var entries: [String: (fetchedAt: TimeInterval, executables: Set<String>)] = [:]

        func get(_ pathEnv: String) -> Set<String>? {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[pathEnv], (now - entry.fetchedAt) <= Self.ttlSeconds else {
                entries.removeValue(forKey: pathEnv)
                return nil
            }
            return entry.executables
        }

        func set(_ pathEnv: String, executables: Set<String>) {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            if entries.count >= 8 {
                entries.removeAll()
            }
            entries[pathEnv] = (now, executables)
            lock.unlock()
        }
    }

    /// ログインシェルの `$PATH` にある実行ファイル・alias・組み込みを合わせた一覧。
    /// ディレクトリを走査するためメインスレッドから呼ばない。
    public static func commandNames(pathEnv: String, aliases: [String]) -> [String] {
        var seen = executables(in: pathEnv)
        seen.formUnion(shellBuiltins)
        seen.formUnion(aliases.filter { !$0.isEmpty })
        return seen.sorted()
    }

    private static func executables(in pathEnv: String) -> Set<String> {
        if let cached = PathExecutablesCache.shared.get(pathEnv) { return cached }
        var found = Set<String>()
        let fm = FileManager.default
        var visitedDirs = Set<String>()
        for rawDir in pathEnv.split(separator: ":") {
            let dir = String(rawDir)
            guard !dir.isEmpty, visitedDirs.insert(dir).inserted else { continue }
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in items where !name.hasPrefix(".") && !found.contains(name) {
                if fm.isExecutableFile(atPath: (dir as NSString).appendingPathComponent(name)) {
                    found.insert(name)
                }
            }
        }
        PathExecutablesCache.shared.set(pathEnv, executables: found)
        return found
    }

    public static func completions(for input: String, cwd currentCwd: String, commandNames: [String]) -> (tokenStart: String.Index, commonInput: String?, candidates: [TerminalCompletionCandidate]) {
        let (tokenStart, isCommandPosition) = TerminalCompletionHelper.parseActiveToken(in: input)
        let rawToken = String(input[tokenStart...])
        let token = TerminalCompletionHelper.unescapeShellPath(rawToken)
        let basePrefix = String(input[..<tokenStart])

        // Command completion (first word, non-path token)
        if isCommandPosition && !token.isEmpty && !token.contains("/") && !token.hasPrefix(".") && !token.hasPrefix("~") {
            let matches = commandNames.filter { $0.hasPrefix(token) }
            guard let first = matches.first else {
                return (tokenStart, nil, [])
            }

            var common = first
            for candidate in matches.dropFirst() {
                common = commonPrefix(common, candidate)
                if common.isEmpty { break }
            }

            let limited = matches.prefix(40).map { name in
                TerminalCompletionCandidate(
                    id: "cmd:\(name)",
                    label: name,
                    replacement: basePrefix + name,
                    isDirectory: false,
                    isCommand: true
                )
            }
            let commonInput: String?
            if matches.count == 1 {
                commonInput = basePrefix + first
            } else if common.count > token.count {
                commonInput = basePrefix + common
            } else {
                commonInput = nil
            }
            return (tokenStart, commonInput, Array(limited))
        }

        // Path completion (supports empty token after space, ~, ~/..., absolute /..., relative paths, and escaped spaces)
        let expandedToken: String
        let tokenDisplayPrefix: String
        if token == "~" {
            return (
                tokenStart,
                basePrefix + "~/",
                [TerminalCompletionCandidate(id: "path:~/", label: "~/", replacement: basePrefix + "~/", isDirectory: true, isCommand: false)]
            )
        } else if token.hasPrefix("~/") {
            expandedToken = NSHomeDirectory() + String(token.dropFirst(1))
            let nsTok = token as NSString
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else {
                let dir = nsTok.deletingLastPathComponent
                tokenDisplayPrefix = dir.hasSuffix("/") ? dir : (dir + "/")
            }
        } else if token.hasPrefix("/") {
            expandedToken = token
            let nsTok = token as NSString
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else {
                let dir = nsTok.deletingLastPathComponent
                tokenDisplayPrefix = dir.hasSuffix("/") ? dir : (dir + "/")
            }
        } else if token.isEmpty {
            expandedToken = currentCwd + "/"
            tokenDisplayPrefix = ""
        } else {
            expandedToken = (currentCwd as NSString).appendingPathComponent(token)
            if token.hasSuffix("/") {
                tokenDisplayPrefix = token
            } else if let slash = token.lastIndex(of: "/") {
                tokenDisplayPrefix = String(token[...slash])
            } else {
                tokenDisplayPrefix = ""
            }
        }

        let nsExpanded = expandedToken as NSString
        let searchDir: String
        let prefix: String
        if token.isEmpty || token.hasSuffix("/") {
            searchDir = expandedToken
            prefix = ""
        } else {
            searchDir = nsExpanded.deletingLastPathComponent
            prefix = nsExpanded.lastPathComponent
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: searchDir) else {
            return (tokenStart, nil, [])
        }

        let showHidden = prefix.hasPrefix(".")
        let matches = entries.filter { name in
            if !showHidden && name.hasPrefix(".") { return false }
            return prefix.isEmpty || name.hasPrefix(prefix)
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        guard let first = matches.first else {
            return (tokenStart, nil, [])
        }

        var common = first
        for candidate in matches.dropFirst() {
            common = commonPrefix(common, candidate)
            if common.isEmpty { break }
        }

        let escapedDisplayPrefix = TerminalCompletionHelper.escapeShellPath(tokenDisplayPrefix)
        let fm = FileManager.default
        let candidates: [TerminalCompletionCandidate] = matches.prefix(40).map { name in
            let fullMatchPath = (searchDir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            let dirFlag = fm.fileExists(atPath: fullMatchPath, isDirectory: &isDir) && isDir.boolValue
            let label = dirFlag ? name + "/" : name
            let escapedName = TerminalCompletionHelper.escapeShellPath(name) + (dirFlag ? "/" : "")
            let replacement = basePrefix + escapedDisplayPrefix + escapedName
            return TerminalCompletionCandidate(
                id: "path:\(fullMatchPath)",
                label: label,
                replacement: replacement,
                isDirectory: dirFlag,
                isCommand: false
            )
        }

        let commonInput: String?
        if matches.count == 1, let only = candidates.first {
            commonInput = only.replacement
        } else if common.count > prefix.count {
            commonInput = basePrefix + escapedDisplayPrefix + TerminalCompletionHelper.escapeShellPath(common)
        } else {
            commonInput = nil
        }

        return (tokenStart, commonInput, candidates)
    }

    public static func gitBranch(in directory: String) -> String? {
        var url = URL(fileURLWithPath: directory)
        let fm = FileManager.default
        for _ in 0..<12 {
            let dotGit = url.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                let headURL: URL
                if isDir.boolValue {
                    headURL = dotGit.appendingPathComponent("HEAD")
                } else if let pointer = try? String(contentsOf: dotGit, encoding: .utf8),
                          pointer.hasPrefix("gitdir:") {
                    let rawPath = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let gitDirURL = rawPath.hasPrefix("/")
                        ? URL(fileURLWithPath: rawPath)
                        : url.appendingPathComponent(rawPath)
                    headURL = gitDirURL.appendingPathComponent("HEAD")
                } else {
                    return nil
                }
                if let head = try? String(contentsOf: headURL, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines) {
                    if head.hasPrefix("ref: refs/heads/") {
                        return String(head.dropFirst("ref: refs/heads/".count))
                    }
                    return String(head.prefix(7))
                }
                return nil
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    private static func commonPrefix(_ a: String, _ b: String) -> String {
        var result = ""
        for (ca, cb) in zip(a, b) {
            if ca == cb {
                result.append(ca)
            } else {
                break
            }
        }
        return result
    }
}
