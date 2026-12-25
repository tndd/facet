import AppKit
import FacetCore
import SwiftUI

/// Warp-style Quick Terminal mode inside the floating Launcher panel.
/// - Upper pane: scrollable command blocks (command, cwd, status, duration, ANSI-styled output, copy/rerun).
/// - Lower pane: dedicated modern input editor separated clearly from output.
/// - Seamlessly switches to native fullscreen `TerminalScreenView` when running TUI apps (`vim`, `less`, `top`, etc.).
struct TerminalModeView: View {
    @ObservedObject var vm: LauncherViewModel
    @ObservedObject var session: TerminalSession
    let scale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var inputFocused: Bool
    @State private var copiedBlockID: UUID?

    private var isDark: Bool { colorScheme == .dark }
    private var terminalAccent: Color { Color(red: 0.24, green: 0.78, blue: 0.68) }
    private var outputFontSize: CGFloat { max(11.5, min(14.5, round(12.2 * scale))) }
    private var inputFontSize: CGFloat { max(12.5, min(16.0, round(13.5 * scale))) }

    var body: some View {
        VStack(spacing: 0) {
            terminalTopBar

            Divider().opacity(isDark ? 0.50 : 0.35)

            if session.isFullscreenTerminalActive {
                fullscreenTUIPane
            } else {
                warpOutputBlocksPane
                warpInputDock
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            session.updateAppearance(isDark: isDark)
            if !session.isFullscreenTerminalActive {
                inputFocused = true
            }
        }
        .onChange(of: colorScheme) { _, newScheme in
            session.updateAppearance(isDark: newScheme == .dark)
        }
        .onChange(of: session.isFullscreenTerminalActive) { _, isFullscreen in
            if !isFullscreen {
                inputFocused = true
                DispatchQueue.main.async {
                    inputFocused = true
                }
            }
        }
    }

    // MARK: - Top Status Header

    private var terminalTopBar: some View {
        HStack(spacing: round(8 * scale)) {
            ZStack {
                RoundedRectangle(cornerRadius: round(6.5 * scale), style: .continuous)
                    .fill(terminalAccent.opacity(0.18))
                Image(systemName: "terminal.fill")
                    .font(.system(size: round(12 * scale), weight: .semibold))
                    .foregroundStyle(terminalAccent)
            }
            .frame(width: round(24 * scale), height: round(24 * scale))

            Text("クイックターミナル")
                .font(.system(size: round(12.5 * scale), weight: .semibold))
                .foregroundStyle(.primary)

            if session.isFullscreenTerminalActive {
                HStack(spacing: round(4 * scale)) {
                    Circle()
                        .fill(terminalAccent)
                        .frame(width: round(6 * scale), height: round(6 * scale))
                    Text(session.isAlternateScreen ? "TUI 実行中" : "端末ビュー")
                        .font(.system(size: round(10.5 * scale), weight: .semibold))
                }
                .foregroundStyle(terminalAccent)
                .padding(.horizontal, round(7 * scale))
                .padding(.vertical, round(2.5 * scale))
                .background(terminalAccent.opacity(0.15), in: Capsule())
            } else if !session.isShellReady {
                HStack(spacing: round(5 * scale)) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                    Text("シェル起動中…")
                        .font(.system(size: round(10.5 * scale)))
                        .foregroundStyle(.secondary)
                }
            } else if session.isCommandRunning {
                HStack(spacing: round(5 * scale)) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                    Text("実行中")
                        .font(.system(size: round(10.5 * scale), weight: .medium))
                        .foregroundStyle(terminalAccent)
                }
            }

            if !session.terminalTitle.isEmpty && session.isFullscreenTerminalActive {
                Text(session.terminalTitle)
                    .font(.system(size: round(10.5 * scale), design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: round(6 * scale))

            if session.isCommandRunning {
                Button {
                    session.interrupt()
                } label: {
                    HStack(spacing: round(3 * scale)) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: round(8.5 * scale)))
                        Text("中断 ⌃C")
                            .font(.system(size: round(10 * scale), weight: .medium))
                    }
                    .foregroundStyle(Color.red.opacity(0.92))
                    .padding(.horizontal, round(7 * scale))
                    .padding(.vertical, round(3 * scale))
                    .background(Color.red.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !session.isAlternateScreen {
                Button {
                    session.forceFullscreenView.toggle()
                } label: {
                    HStack(spacing: round(3.5 * scale)) {
                        Image(systemName: session.forceFullscreenView ? "rectangle.split.1x2" : "rectangle.inset.filled")
                            .font(.system(size: round(10 * scale)))
                        Text(session.forceFullscreenView ? "ブロック表示" : "端末ビュー")
                            .font(.system(size: round(10 * scale), weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, round(7 * scale))
                    .padding(.vertical, round(3 * scale))
                    .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("ブロックUIと直接端末ビューを切り替え")
            }

            if !session.blocks.isEmpty && !session.isFullscreenTerminalActive {
                Button {
                    session.clearBlocks()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: round(10.5 * scale), weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: round(22 * scale), height: round(22 * scale))
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("出力ブロックをクリア (⌘K)")
            }

            Button {
                vm.returnToAllMode()
            } label: {
                HStack(spacing: round(3 * scale)) {
                    Text("Esc")
                        .font(.system(size: round(9.5 * scale), weight: .semibold, design: .rounded))
                    Text("戻る")
                        .font(.system(size: round(10 * scale), weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, round(7 * scale))
                .padding(.vertical, round(3 * scale))
                .background(Color.primary.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("空行で Esc を押すとランチャーへ戻ります")
        }
        .padding(.horizontal, round(13 * scale))
        .padding(.vertical, round(8 * scale))
    }

    // MARK: - Fullscreen TUI Pane (vim / less / top / etc.)

    private var fullscreenTUIPane: some View {
        VStack(spacing: 0) {
            TerminalScreenView(
                session: session,
                fontSize: outputFontSize,
                isDark: isDark
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(isDark ? 0.45 : 0.30)

            HStack(spacing: round(10 * scale)) {
                HStack(spacing: round(4 * scale)) {
                    Image(systemName: "keyboard")
                        .font(.system(size: round(10 * scale)))
                    Text("キー入力（Esc / 矢印 / ⌃キー）はそのまま端末へ送信されています")
                        .font(.system(size: round(10 * scale)))
                }
                .foregroundStyle(.secondary)

                Spacer()

                if session.isAlternateScreen {
                    Text("終了すると自動でブロック表示に戻ります")
                        .font(.system(size: round(10 * scale)))
                        .foregroundStyle(.secondary.opacity(0.85))
                }
            }
            .padding(.horizontal, round(12 * scale))
            .padding(.vertical, round(6 * scale))
            .background(isDark ? Color.black.opacity(0.24) : Color.black.opacity(0.04))
        }
    }

    // MARK: - Upper Pane: Warp-Style Command Blocks

    private var warpOutputBlocksPane: some View {
        Group {
            if session.blocks.isEmpty {
                emptyOutputState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: round(10 * scale)) {
                            ForEach(session.blocks) { block in
                                TerminalBlockCard(
                                    block: block,
                                    scale: scale,
                                    fontSize: outputFontSize,
                                    isDark: isDark,
                                    accent: terminalAccent,
                                    isCopied: copiedBlockID == block.id,
                                    onCopy: { copyBlockOutput(block) },
                                    onRerun: {
                                        if !session.isCommandRunning {
                                            session.executeCommand(block.command)
                                        }
                                    },
                                    onToggleCollapse: {
                                        session.toggleCollapse(blockID: block.id)
                                    }
                                )
                                .id(block.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("terminal-bottom-anchor")
                        }
                        .padding(.horizontal, round(12 * scale))
                        .padding(.vertical, round(10 * scale))
                    }
                    .onChange(of: session.blocks.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: session.blocks.last?.plainText.count) { _, _ in
                        proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDark ? Color.black.opacity(0.16) : Color.black.opacity(0.025))
    }

    private var emptyOutputState: some View {
        VStack(spacing: round(10 * scale)) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: round(12 * scale), style: .continuous)
                    .fill(terminalAccent.opacity(0.12))
                    .frame(width: round(42 * scale), height: round(42 * scale))
                Image(systemName: "terminal")
                    .font(.system(size: round(19 * scale), weight: .medium))
                    .foregroundStyle(terminalAccent)
            }

            VStack(spacing: round(3 * scale)) {
                Text("使い捨てクイックターミナル")
                    .font(.system(size: round(13 * scale), weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.9))
                Text("コマンドごとに出力ブロックが分かれます · vim / less 等の対話アプリもそのまま動作します")
                    .font(.system(size: round(10.5 * scale)))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: round(8 * scale)) {
                keyHintChip(key: "↩", label: "実行")
                keyHintChip(key: "⇧↩", label: "改行")
                keyHintChip(key: "↑↓", label: "履歴")
                keyHintChip(key: "Tab", label: "パス補完")
                keyHintChip(key: "⌃C", label: "中断")
                keyHintChip(key: "Esc", label: "戻る")
            }
            .padding(.top, round(2 * scale))

            if let err = session.lastError {
                Text(err)
                    .font(.system(size: round(11 * scale), weight: .medium))
                    .foregroundStyle(.red)
                    .padding(.top, round(4 * scale))
            }

            Spacer()
        }
        .padding(.horizontal, round(20 * scale))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inputSubmitColor: Color {
        let isEmpty = vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (isEmpty && !session.isCommandRunning) ? Color.secondary : terminalAccent
    }

    private var inputBorderColor: Color {
        let base: Color = session.isCommandRunning ? Color.orange : terminalAccent
        return base.opacity(inputFocused ? 0.55 : 0.22)
    }

    private var inputBoxBackground: Color {
        isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.75)
    }

    private var dockBackground: Color {
        isDark ? Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.78) : Color.white.opacity(0.52)
    }

    // MARK: - Lower Pane: Warp-Style Dedicated Input Editor

    private var warpInputDock: some View {
        VStack(alignment: .leading, spacing: round(6 * scale)) {
            inputContextLine
            inputEditorBox
        }
        .padding(.horizontal, round(12 * scale))
        .padding(.top, round(9 * scale))
        .padding(.bottom, round(11 * scale))
        .background(dockBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10))
                .frame(height: 1)
        }
    }

    private var inputContextLine: some View {
        HStack(spacing: round(7 * scale)) {
            HStack(spacing: round(4 * scale)) {
                Image(systemName: "folder.fill")
                    .font(.system(size: round(9.5 * scale)))
                    .foregroundStyle(terminalAccent.opacity(0.9))
                Text(LauncherPathUtilities.abbreviatePath(session.currentCwd))
                    .font(.system(size: round(10.5 * scale), weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.82))
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            if let branch = session.currentGitBranch {
                HStack(spacing: round(3 * scale)) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: round(9 * scale), weight: .semibold))
                    Text(branch)
                        .font(.system(size: round(10 * scale), weight: .medium, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.purple.opacity(isDark ? 0.92 : 0.80))
                .padding(.horizontal, round(6 * scale))
                .padding(.vertical, round(1.5 * scale))
                .background(Color.purple.opacity(0.14), in: Capsule())
            }

            Spacer(minLength: round(6 * scale))

            if session.isCommandRunning {
                Text("実行中 · Enter で標準入力へ送信 · ⌃C で中断")
                    .font(.system(size: round(9.5 * scale), weight: .medium))
                    .foregroundStyle(terminalAccent)
            } else {
                Text(vm.query.isEmpty ? "空行で Esc するとランチャーへ戻ります" : "↩ 実行 · ⇧↩ 改行 · Esc クリア")
                    .font(.system(size: round(9.5 * scale)))
                    .foregroundStyle(Color.secondary.opacity(0.85))
            }
        }
    }

    private var inputEditorBox: some View {
        let promptSymbol = session.isCommandRunning ? "›" : "❯"
        let promptColor: Color = session.isCommandRunning ? Color.orange : terminalAccent
        let placeholder = session.isCommandRunning
            ? "標準入力を送信…"
            : "コマンドを入力…（例: ls -la, git status, vim README.md）"

        return HStack(alignment: .top, spacing: round(8 * scale)) {
            Text(promptSymbol)
                .font(.system(size: inputFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(promptColor)
                .padding(.top, round(1 * scale))

            TextField(placeholder, text: $vm.query, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: inputFontSize, weight: .regular, design: .monospaced))
                .lineLimit(1...6)
                .focused($inputFocused)
                .disableAutocorrection(true)

            if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: round(12.5 * scale)))
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, round(2 * scale))
            }

            Button {
                vm.submitTerminalInput()
            } label: {
                Image(systemName: "return")
                    .font(.system(size: round(11 * scale), weight: .semibold))
                    .foregroundStyle(inputSubmitColor)
                    .frame(width: round(22 * scale), height: round(22 * scale))
                    .background(terminalAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: round(6 * scale), style: .continuous))
            }
            .buttonStyle(.plain)
            .help("実行 (Enter)")
        }
        .padding(.horizontal, round(10 * scale))
        .padding(.vertical, round(8 * scale))
        .background(
            RoundedRectangle(cornerRadius: round(10 * scale), style: .continuous)
                .fill(inputBoxBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: round(10 * scale), style: .continuous)
                .strokeBorder(inputBorderColor, lineWidth: inputFocused ? 1.1 : 0.75)
        )
    }

    private func keyHintChip(key: String, label: String) -> some View {
        HStack(spacing: round(3 * scale)) {
            Text(key)
                .font(.system(size: round(9 * scale), weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, round(4.5 * scale))
                .padding(.vertical, round(1.5 * scale))
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: round(4 * scale), style: .continuous))
            Text(label)
                .font(.system(size: round(9.5 * scale)))
                .foregroundStyle(.secondary)
        }
    }

    private func copyBlockOutput(_ block: TerminalBlockModel) {
        let content = block.plainText.isEmpty ? block.command : block.plainText
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedBlockID = block.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedBlockID == block.id {
                copiedBlockID = nil
            }
        }
    }
}

// MARK: - Individual Warp-Style Command Block Card

private struct TerminalBlockCard: View {
    let block: TerminalBlockModel
    let scale: CGFloat
    let fontSize: CGFloat
    let isDark: Bool
    let accent: Color
    let isCopied: Bool
    let onCopy: () -> Void
    let onRerun: () -> Void
    let onToggleCollapse: () -> Void

    private var cardBackground: Color {
        isDark ? Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.76) : Color.white.opacity(0.78)
    }

    private var cardBorderColor: Color {
        if (block.exitCode ?? 0) != 0 {
            return Color.red.opacity(0.32)
        }
        return isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
    }

    private var statusColor: Color {
        if block.isRunning { return accent }
        if let code = block.exitCode, code != 0 { return Color.red }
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
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(3)

                Spacer(minLength: round(6 * scale))

                Text(LauncherPathUtilities.abbreviatePath(block.cwd))
                    .font(.system(size: round(9.5 * scale), design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.head)

                if let duration = block.durationText {
                    Text(duration)
                        .font(.system(size: round(9.5 * scale), design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                statusBadge

                if !block.plainText.isEmpty {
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
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("このコマンドを再実行")
                }

                if !block.renderedLines.isEmpty {
                    Button(action: onToggleCollapse) {
                        Image(systemName: block.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: round(9.5 * scale), weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(block.isCollapsed ? "出力を展開" : "出力を折りたたむ")
                }
            }
            .padding(.horizontal, round(10 * scale))
            .padding(.vertical, round(7 * scale))
            .background(isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.03))

            // Block Output Body
            if !block.isCollapsed {
                if !block.renderedLines.isEmpty {
                    Divider().opacity(isDark ? 0.25 : 0.16)

                    VStack(alignment: .leading, spacing: round(4 * scale)) {
                        if block.truncatedLineCount > 0 {
                            Text("… 先頭 \(block.truncatedLineCount) 行を省略しました …")
                                .font(.system(size: round(9.5 * scale), design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Text(TerminalColorPalette.attributedString(for: block.renderedLines, fontSize: fontSize, isDark: isDark))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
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
                    .foregroundStyle(.secondary)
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

    @ViewBuilder
    private var statusBadge: some View {
        if block.isRunning {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.72)
        } else if let code = block.exitCode {
            if code == 0 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: round(11 * scale)))
                    .foregroundStyle(Color.green.opacity(0.85))
            } else {
                Text("exit \(code)")
                    .font(.system(size: round(9.5 * scale), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, round(5.5 * scale))
                    .padding(.vertical, round(1.5 * scale))
                    .background(Color.red.opacity(0.14), in: Capsule())
            }
        }
    }
}
