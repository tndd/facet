import FacetCore
import Foundation

struct TerminalBlockModel: Identifiable, Equatable {
    let id: UUID
    let command: String
    let cwd: String
    let startedAt: Date
    var finishedAt: Date?
    var exitCode: Int?
    var isRunning: Bool
    var usedAlternateScreen: Bool
    var renderedLines: [[TerminalStyledSpan]]
    var plainText: String
    var truncatedLineCount: Int
    var outputRevision: UInt64 = 0
    var isCollapsed: Bool = false
    /// 実行中にシェル自体が終了した。`exitCode` はシェルの終了状態で、不明なら nil。
    var shellExited: Bool = false

    var failed: Bool {
        shellExited ? exitCode != 0 : (exitCode ?? 0) != 0
    }

    static func == (lhs: TerminalBlockModel, rhs: TerminalBlockModel) -> Bool {
        lhs.id == rhs.id
            && lhs.command == rhs.command
            && lhs.cwd == rhs.cwd
            && lhs.startedAt == rhs.startedAt
            && lhs.finishedAt == rhs.finishedAt
            && lhs.exitCode == rhs.exitCode
            && lhs.isRunning == rhs.isRunning
            && lhs.usedAlternateScreen == rhs.usedAlternateScreen
            && lhs.truncatedLineCount == rhs.truncatedLineCount
            && lhs.outputRevision == rhs.outputRevision
            && lhs.isCollapsed == rhs.isCollapsed
            && lhs.shellExited == rhs.shellExited
    }

    var durationText: String? {
        guard let finishedAt else { return nil }
        let elapsed = max(0, finishedAt.timeIntervalSince(startedAt))
        if elapsed < 0.01 { return nil }
        if elapsed < 1.0 {
            return String(format: "%.0fms", elapsed * 1000)
        }
        if elapsed < 60.0 {
            return String(format: "%.1fs", elapsed)
        }
        let mins = Int(elapsed) / 60
        let secs = Int(elapsed) % 60
        return "\(mins)m\(secs)s"
    }
}
