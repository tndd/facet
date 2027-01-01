import AppKit
import FacetCore
import SwiftUI

// MARK: - Individual Warp-Style Command Block Card (Launcher-matched translucent glass)

struct TerminalBlockCard: View, Equatable {
    let block: TerminalBlockModel
    let scale: CGFloat
    let fontSize: CGFloat
    let isDark: Bool
    let accent: Color
    let isCopied: Bool
    let onCopy: () -> Void
    let onRerun: () -> Void
    let onToggleCollapse: () -> Void

    static func == (lhs: TerminalBlockCard, rhs: TerminalBlockCard) -> Bool {
        lhs.block == rhs.block
            && abs(lhs.scale - rhs.scale) < 0.001
            && abs(lhs.fontSize - rhs.fontSize) < 0.01
            && lhs.isDark == rhs.isDark
            && lhs.isCopied == rhs.isCopied
    }

    private var cardBackground: Color {
        Color.primary.opacity(isDark ? 0.055 : 0.04)
    }

    private var headerBackground: Color {
        Color.primary.opacity(isDark ? 0.035 : 0.03)
    }

    private var cardBorderColor: Color {
        if block.failed {
            return Color.red.opacity(0.32)
        }
        return Color.primary.opacity(isDark ? 0.11 : 0.09)
    }

    private var statusColor: Color {
        if block.isRunning { return accent }
        if block.failed { return Color.red }
        return Color.green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Block Header
            HStack(spacing: round(7 * scale)) {
                Text("$")
                    .font(.system(size: round(11.5 * scale), weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor.opacity(0.9))

                Text(block.command)
                    .font(.system(size: round(12 * scale), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.primary)
                    .textSelection(.enabled)
                    .lineLimit(3)

                Spacer(minLength: round(6 * scale))

                Text(LauncherPathUtilities.abbreviatePath(block.cwd))
                    .font(.system(size: round(9.5 * scale), design: .monospaced))
                    .foregroundStyle(Color.secondary.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.head)

                if let duration = block.durationText {
                    Text(duration)
                        .font(.system(size: round(9.5 * scale), design: .monospaced))
                        .foregroundStyle(Color.secondary)
                }

                statusBadge

                if !block.plainText.isEmpty || !block.renderedLines.isEmpty {
                    let copyIconColor: Color = isCopied ? accent : Color.secondary
                    Button(action: onCopy) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: round(10 * scale), weight: .medium))
                            .foregroundStyle(copyIconColor)
                    }
                    .buttonStyle(.plain)
                    .help("出力をコピー")
                }

                if !block.isRunning {
                    Button(action: onRerun) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: round(10 * scale), weight: .medium))
                            .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("このコマンドを再実行")
                }

                if !block.renderedLines.isEmpty {
                    Button(action: onToggleCollapse) {
                        Image(systemName: block.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: round(9.5 * scale), weight: .semibold))
                            .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(block.isCollapsed ? "出力を展開" : "出力を折りたたむ")
                }
            }
            .padding(.horizontal, round(10 * scale))
            .padding(.vertical, round(7 * scale))
            .background(headerBackground)

            // Block Output Body
            if !block.isCollapsed {
                if !block.renderedLines.isEmpty {
                    Divider().opacity(isDark ? 0.25 : 0.16)

                    VStack(alignment: .leading, spacing: round(4 * scale)) {
                        if block.truncatedLineCount > 0 {
                            Text("… 先頭 \(block.truncatedLineCount) 行を省略しました …")
                                .font(.system(size: round(9.5 * scale), design: .monospaced))
                                .foregroundStyle(Color.secondary)
                        }

                        TerminalBlockOutputView(
                            lines: block.renderedLines,
                            revision: block.outputRevision,
                            fontSize: fontSize,
                            isDark: isDark
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, round(10 * scale))
                    .padding(.vertical, round(8 * scale))
                } else if block.usedAlternateScreen && !block.isRunning {
                    Divider().opacity(isDark ? 0.20 : 0.14)
                    HStack(spacing: round(5 * scale)) {
                        Image(systemName: "macwindow")
                            .font(.system(size: round(9.5 * scale)))
                        Text("フルスクリーン対話セッションを終了しました")
                            .font(.system(size: round(10 * scale)))
                    }
                    .foregroundStyle(Color.secondary)
                    .padding(.horizontal, round(10 * scale))
                    .padding(.vertical, round(6 * scale))
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: round(10 * scale), style: .continuous)
                .fill(cardBackground)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(statusColor.opacity(block.isRunning ? 0.9 : 0.65))
                .frame(width: 2.5)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .padding(.vertical, round(6 * scale))
                .padding(.leading, 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: round(10 * scale), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: round(10 * scale), style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 0.75)
        )
    }

    private var statusText: String {
        let code = block.exitCode.map { "exit \($0)" }
        guard block.shellExited else { return code ?? "" }
        return "シェル終了 " + (code ?? "（状態不明）")
    }

    @ViewBuilder
    private var statusBadge: some View {
        if block.isRunning {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.72)
        } else if block.exitCode != nil || block.shellExited {
            if !block.failed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: round(11 * scale)))
                    .foregroundStyle(Color.green.opacity(0.85))
            } else {
                Text(statusText)
                    .font(.system(size: round(9.5 * scale), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, round(5.5 * scale))
                    .padding(.vertical, round(1.5 * scale))
                    .background(Color.red.opacity(0.14), in: Capsule())
            }
        }
    }
}
