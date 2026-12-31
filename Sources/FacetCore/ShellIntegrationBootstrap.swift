import Foundation

/// クイックターミナルが起動するシェルと、OSC 633 を出力させる一時起動ファイル。
public struct ShellLaunchSpec: Sendable {
    public let shellPath: String
    public let argv: [String]
    public let extraEnv: [String: String]
    /// セッション終了時に削除する一時ディレクトリ。
    public let tempDirectory: URL?

    public func removeTemporaryFiles() {
        if let tempDirectory { try? FileManager.default.removeItem(at: tempDirectory) }
    }
}

public enum ShellIntegrationBootstrap {
    public static func makeLaunchSpec(
        shellPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ShellLaunchSpec {
        let shellPath = shellPath ?? resolveShellPath(environment: environment)
        let name = (shellPath as NSString).lastPathComponent
        if name == "zsh", let zdotDir = createZshIntegrationDirectory() {
            return ShellLaunchSpec(
                shellPath: shellPath,
                argv: [shellPath, "-l", "-i"],
                extraEnv: [
                    "ZDOTDIR": zdotDir.path,
                    "FACET_ORIG_ZDOTDIR": environment["ZDOTDIR"] ?? NSHomeDirectory(),
                    "POWERLEVEL9K_INSTANT_PROMPT": "off"
                ],
                tempDirectory: zdotDir
            )
        }
        if name == "bash", let rcDir = createBashIntegrationDirectory() {
            let rcFile = rcDir.appendingPathComponent("facet.bashrc").path
            return ShellLaunchSpec(shellPath: shellPath, argv: [shellPath, "--rcfile", rcFile, "-i"],
                                   extraEnv: [:], tempDirectory: rcDir)
        }
        return ShellLaunchSpec(shellPath: shellPath, argv: [shellPath, "-i"], extraEnv: [:], tempDirectory: nil)
    }

    private static func resolveShellPath(environment: [String: String]) -> String {
        if let envShell = environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if FileManager.default.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/bash"
    }

    private static func createZshIntegrationDirectory() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("facet-zdotdir-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            // ユーザーの .zshenv が ZDOTDIR を変えると以降の起動ファイルがそちらから読まれ、
            // 統合が失われるため、変更後の値を控えてこのディレクトリへ戻す。
            let zshenv = """
            __facet_zdotdir="$ZDOTDIR"
            export ZDOTDIR="${FACET_ORIG_ZDOTDIR:-$HOME}"
            if [[ -f "${ZDOTDIR}/.zshenv" ]]; then
                source "${ZDOTDIR}/.zshenv"
            fi
            export FACET_ORIG_ZDOTDIR="${ZDOTDIR:-$HOME}"
            export ZDOTDIR="$__facet_zdotdir"
            unset __facet_zdotdir
            """
            let zprofile = """
            if [[ -f "${FACET_ORIG_ZDOTDIR:-$HOME}/.zprofile" ]]; then
                source "${FACET_ORIG_ZDOTDIR:-$HOME}/.zprofile"
            fi
            """
            let zshrc = """
            export ZDOTDIR="${FACET_ORIG_ZDOTDIR:-$HOME}"
            if [[ -f "${ZDOTDIR}/.zshrc" ]]; then
                source "${ZDOTDIR}/.zshrc"
            fi
            unsetopt zle prompt_sp prompt_cr 2>/dev/null
            PROMPT=""
            RPROMPT=""
            PS1=""
            RPS1=""
            PROMPT2=""
            SPROMPT=""
            precmd_functions=()
            preexec_functions=()
            __facet_preexec() {
                stty echo 2>/dev/null
                printf '\\033]633;C\\007'
            }
            __facet_precmd() {
                local __facet_ec=$?
                stty -echo 2>/dev/null
                printf '\\033]633;D;%d\\007\\033]633;P;Cwd=%s\\007\\033]633;A\\007' "$__facet_ec" "$PWD"
            }
            preexec_functions=(__facet_preexec)
            precmd_functions=(__facet_precmd)
            printf '\\033]633;P;Path=%s\\007\\033]633;P;Aliases=%s\\007' "$PATH" "${(j:,:)${(k)aliases}}"
            """
            let zlogin = """
            if [[ -f "${FACET_ORIG_ZDOTDIR:-$HOME}/.zlogin" ]]; then
                source "${FACET_ORIG_ZDOTDIR:-$HOME}/.zlogin"
            fi
            """

            try zshenv.write(to: dir.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
            try zprofile.write(to: dir.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
            try zshrc.write(to: dir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try zlogin.write(to: dir.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)
            return dir
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private static func createBashIntegrationDirectory() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("facet-bashrc-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bashrc = """
            if [ -f /etc/profile ]; then source /etc/profile; fi
            if [ -f "$HOME/.bash_profile" ]; then source "$HOME/.bash_profile"; fi
            if [ -f "$HOME/.bashrc" ]; then source "$HOME/.bashrc"; fi
            PS1=""
            PS2=""
            __facet_running=0
            __facet_preexec() {
                if [ "$__facet_running" = "0" ] && [ "$BASH_COMMAND" != "__facet_precmd" ]; then
                    __facet_running=1
                    stty echo 2>/dev/null
                    printf '\\033]633;C\\007'
                fi
            }
            __facet_precmd() {
                local __facet_ec=$?
                __facet_running=0
                stty -echo 2>/dev/null
                printf '\\033]633;D;%d\\007\\033]633;P;Cwd=%s\\007\\033]633;A\\007' "$__facet_ec" "$PWD"
            }
            trap '__facet_preexec' DEBUG
            PROMPT_COMMAND="__facet_precmd"
            printf '\\033]633;P;Path=%s\\007\\033]633;P;Aliases=%s\\007' "$PATH" "$(compgen -a 2>/dev/null | paste -sd, -)"
            """
            try bashrc.write(to: dir.appendingPathComponent("facet.bashrc"), atomically: true, encoding: .utf8)
            return dir
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }
}
