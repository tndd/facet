import AppKit
import FacetCore
import SwiftUI

/// Warp-style Quick Terminal body hosted directly underneath the unified Launcher input header.
/// Preserves the Launcher's native glass material with zero jarring dark box overlay,
/// flows command output blocks top-down right beneath the input bar (newest block first),
/// and switches seamlessly to native fullscreen `TerminalScreenView` for `vim` / `less` / `top`.
struct TerminalModeView: View {
    @ObservedObject var vm: LauncherViewModel
    @ObservedObject var session: TerminalSession
    let scale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedBlockID: UUID?
    @State private var scrollMetrics = TerminalScrollMetrics(contentHeight: 0, offsetY: 0)

    private var isDark: Bool { colorScheme == .dark }
    private var terminalAccent: Color { Color(red: 0.24, green: 0.78, blue: 0.68) }
    private var outputFontSize: CGFloat { max(11.5, min(14.5, round(12.2 * scale))) }

    var body: some View {
        VStack(spacing: 0) {
            contextBar

            if !vm.terminalCompletions.isEmpty && !session.isFullscreenTerminalActive {
                Divider().opacity(isDark ? 0.28 : 0.2)
                completionBar
            }

            Divider().opacity(isDark ? 0.35 : 0.25)

            if session.isFullscreenTerminalActive {
                fullscreenTUIPane
            } else {
                topDownBlocksPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            session.updateAppearance(isDark: isDark)
        }
        .onChange(of: colorScheme) { _, newScheme in
            session.updateAppearance(isDark: newScheme == .dark)
        }
    }

    // MARK: - Slim Context Bar (matches Launcher noteModeHintBar visual language)

    private var contextBar: some View {
        HStack(spacing: round(8 * scale)) {
            HStack(spacing: round(4.5 * scale)) {
                Image(systemName: "folder.fill")
                    .font(.system(size: round(9.5 * scale)))
                    .foregroundStyle(terminalAccent.opacity(0.9))
                Text(LauncherPathUtilities.abbreviatePath(session.currentCwd))
                    .font(.system(size: round(10.5 * scale), weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            if let branch = session.currentGitBranch {
                HStack(spacing: round(3 * scale)) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: round(8.5 * scale), weight: .semibold))
                    Text(branch)
                        .font(.system(size: round(10 * scale), weight: .medium, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.primary.opacity(0.76))
                .padding(.horizontal, round(6 * scale))
                .padding(.vertical, round(1.5 * scale))
                .background(Color.primary.opacity(0.08), in: Capsule())
            }

            if session.isFullscreenTerminalActive {
                HStack(spacing: round(4 * scale)) {
                    Circle()
                        .fill(terminalAccent)
                        .frame(width: round(5.5 * scale), height: round(5.5 * scale))
                    Text(session.isAlternateScreen ? "TUI 実行中" : "端末ビュー")
                        .font(.system(size: round(10 * scale), weight: .semibold))
                }
                .foregroundStyle(terminalAccent)
                .padding(.horizontal, round(6.5 * scale))
                .padding(.vertical, round(1.5 * scale))
                .background(terminalAccent.opacity(0.14), in: Capsule())
            } else if !session.isShellReady {
                HStack(spacing: round(4 * scale)) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                    Text("起動中…")
                        .font(.system(size: round(10 * scale)))
                        .foregroundStyle(Color.secondary)
                }
            } else if session.isCommandRunning {
                HStack(spacing: round(4 * scale)) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                    Text("実行中")
                        .font(.system(size: round(10 * scale), weight: .medium))
                        .foregroundStyle(terminalAccent)
                }
            }

            Spacer(minLength: round(6 * scale))

            contextActions
        }
        .padding(.horizontal, round(16 * scale))
        .padding(.vertical, round(7 * scale))
    }

    private var contextActions: some View {
        HStack(spacing: round(7 * scale)) {
            if session.isCommandRunning {
                Button {
                    session.interrupt()
                } label: {
                    HStack(spacing: round(3 * scale)) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: round(8 * scale)))
                        Text("中断 ⌃C")
                            .font(.system(size: round(9.5 * scale), weight: .medium))
                    }
                    .foregroundStyle(Color.red.opacity(0.92))
                    .padding(.horizontal, round(6.5 * scale))
                    .padding(.vertical, round(2 * scale))
                    .background(Color.red.opacity(0.13), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !session.isAlternateScreen {
                Button {
                    session.forceFullscreenView.toggle()
                } label: {
                    HStack(spacing: round(3 * scale)) {
                        Image(systemName: session.forceFullscreenView ? "rectangle.split.1x2" : "rectangle.inset.filled")
                            .font(.system(size: round(9.5 * scale)))
                        Text(session.forceFullscreenView ? "ブロック" : "端末")
                            .font(.system(size: round(9.5 * scale), weight: .medium))
                    }
                    .foregroundStyle(Color.secondary)
                    .padding(.horizontal, round(6.5 * scale))
                    .padding(.vertical, round(2 * scale))
                    .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("ブロック表示と直接端末ビューを切り替え")
            }

            if !session.blocks.isEmpty && !session.isFullscreenTerminalActive {
                Button {
                    session.clearBlocks()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: round(10 * scale), weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: round(20 * scale), height: round(20 * scale))
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("出力をクリア (⌘K)")
            }

            Button {
                vm.onRequestHide?()
            } label: {
                keyHintChip(key: "Esc", label: "閉じる")
            }
            .buttonStyle(.plain)
            .help("空行で Esc を押すとランチャーを閉じます")
        }
    }

    // MARK: - Tab Completion Candidates Strip

    private var completionBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: round(5 * scale)) {
                    ForEach(Array(vm.terminalCompletions.enumerated()), id: \.element.id) { idx, candidate in
                        let isSelected = idx == vm.terminalCompletionIndex
                        Button {
                            vm.applyTerminalCompletion(candidate)
                        } label: {
                            HStack(spacing: round(3.5 * scale)) {
                                Image(systemName: candidate.isDirectory ? "folder.fill" : (candidate.isCommand ? "terminal" : "doc"))
                                    .font(.system(size: round(9 * scale)))
                                    .foregroundStyle(isSelected ? terminalAccent : Color.secondary.opacity(0.85))
                                Text(candidate.label)
                                    .font(.system(size: round(10.5 * scale), weight: isSelected ? .semibold : .medium, design: .monospaced))
                                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, round(7 * scale))
                            .padding(.vertical, round(3 * scale))
                            .background(
                                isSelected ? terminalAccent.opacity(isDark ? 0.24 : 0.18) : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: round(5 * scale), style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: round(5 * scale), style: .continuous)
                                    .strokeBorder(isSelected ? terminalAccent.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(candidate.id)
                    }
                }
                .padding(.horizontal, round(12 * scale))
                .padding(.vertical, round(5 * scale))
            }
            .scrollIndicators(.hidden)
            .onChange(of: vm.terminalCompletionIndex) { _, newIdx in
                if vm.terminalCompletions.indices.contains(newIdx) {
                    proxy.scrollTo(vm.terminalCompletions[newIdx].id, anchor: .center)
                }
            }
        }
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

            Divider().opacity(isDark ? 0.35 : 0.25)

            HStack(spacing: round(8 * scale)) {
                Image(systemName: "keyboard")
                    .font(.system(size: round(9.5 * scale)))
                    .foregroundStyle(Color.secondary)
                Text("キー入力（Esc / 矢印 / ⌃キー）はそのまま端末へ送信中")
                    .font(.system(size: round(9.5 * scale)))
                    .foregroundStyle(Color.secondary)
                Spacer()
                if session.isAlternateScreen {
                    Text("終了すると自動でブロック表示に戻ります")
                        .font(.system(size: round(9.5 * scale)))
                        .foregroundStyle(Color.secondary.opacity(0.85))
                }
            }
            .padding(.horizontal, round(14 * scale))
            .padding(.vertical, round(5.5 * scale))
        }
    }

    // MARK: - Top-Down Warp-Style Output Blocks (flows downward right below the input bar)

    private var topDownBlocksPane: some View {
        Group {
            if session.blocks.isEmpty {
                emptyOutputState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: round(9 * scale)) {
                            Color.clear
                                .frame(height: 0)
                                .id("terminal-top-anchor")

                            ForEach(session.blocks.reversed()) { block in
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
                        }
                        .padding(.horizontal, round(12 * scale))
                        .padding(.vertical, round(10 * scale))
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear.preference(
                                    key: TerminalScrollMetricsKey.self,
                                    value: TerminalScrollMetrics(
                                        contentHeight: contentGeo.size.height,
                                        offsetY: -contentGeo.frame(in: .named("terminal-blocks-scroll")).minY
                                    )
                                )
                            }
                        )
                    }
                    .coordinateSpace(name: "terminal-blocks-scroll")
                    .scrollIndicators(.hidden)
                    .overlay(alignment: .trailing) {
                        GeometryReader { containerGeo in
                            ThinScrollIndicator(
                                containerHeight: containerGeo.size.height,
                                contentHeight: scrollMetrics.contentHeight,
                                offsetY: scrollMetrics.offsetY,
                                isDark: isDark
                            )
                        }
                        .allowsHitTesting(false)
                    }
                    .onPreferenceChange(TerminalScrollMetricsKey.self) { metrics in
                        scrollMetrics = metrics
                    }
                    .onChange(of: session.blocks.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("terminal-top-anchor", anchor: .top)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyOutputState: some View {
        VStack(spacing: round(8 * scale)) {
            Spacer()

            Image(systemName: "terminal")
                .font(.system(size: round(22 * scale), weight: .regular))
                .foregroundStyle(Color.secondary.opacity(0.75))

            Text("コマンドを実行するとここに出力ブロックが流れます")
                .font(.system(size: round(12 * scale), weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.82))

            Text("vim / less 等の対話アプリにも対応 · フォーカスを外すと即破棄されます")
                .font(.system(size: round(10.5 * scale)))
                .foregroundStyle(Color.secondary)

            HStack(spacing: round(8 * scale)) {
                keyHintChip(key: "↩", label: "実行")
                keyHintChip(key: "⇧↩", label: "改行")
                keyHintChip(key: "↑↓", label: "履歴")
                keyHintChip(key: "Tab", label: "補完")
                keyHintChip(key: "⌃C", label: "中断")
                keyHintChip(key: "Esc", label: "閉じる")
            }
            .padding(.top, round(3 * scale))

            if let err = session.lastError {
                Text(err)
                    .font(.system(size: round(11 * scale), weight: .medium))
                    .foregroundStyle(Color.red)
                    .padding(.top, round(4 * scale))
            }

            Spacer()
        }
        .padding(.horizontal, round(20 * scale))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func keyHintChip(key: String, label: String) -> some View {
        HStack(spacing: round(3.5 * scale)) {
            Text(key)
                .font(.system(size: round(9.5 * scale), weight: .semibold, design: .rounded))
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, round(5 * scale))
                .padding(.vertical, round(1.5 * scale))
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: round(4 * scale), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: round(4 * scale), style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            Text(label)
                .font(.system(size: round(10 * scale), weight: .medium))
                .foregroundStyle(Color.secondary)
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

// MARK: - Individual Warp-Style Command Block Card (Launcher-matched translucent glass)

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

    @State private var cachedOutput: CachedTerminalOutput?

    private var cardBackground: Color {
        Color.primary.opacity(isDark ? 0.055 : 0.04)
    }

    private var headerBackground: Color {
        Color.primary.opacity(isDark ? 0.035 : 0.03)
    }

    private var cardBorderColor: Color {
        if (block.exitCode ?? 0) != 0 {
            return Color.red.opacity(0.32)
        }
        return Color.primary.opacity(isDark ? 0.11 : 0.09)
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

                        Text(resolvedAttributedOutput)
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
        .onAppear {
            refreshCachedOutputIfNeeded()
        }
        .onChange(of: block.outputRevision) { _, _ in
            refreshCachedOutputIfNeeded()
        }
        .onChange(of: fontSize) { _, _ in
            refreshCachedOutputIfNeeded()
        }
        .onChange(of: isDark) { _, _ in
            refreshCachedOutputIfNeeded()
        }
    }

    private var resolvedAttributedOutput: AttributedString {
        if let cached = cachedOutput,
           cached.revision == block.outputRevision,
           cached.fontSize == fontSize,
           cached.isDark == isDark {
            return cached.value
        }
        return TerminalColorPalette.attributedString(for: block.renderedLines, fontSize: fontSize, isDark: isDark)
    }

    private func refreshCachedOutputIfNeeded() {
        guard !block.renderedLines.isEmpty else {
            cachedOutput = nil
            return
        }
        if let cached = cachedOutput,
           cached.revision == block.outputRevision,
           cached.fontSize == fontSize,
           cached.isDark == isDark {
            return
        }
        cachedOutput = CachedTerminalOutput(
            revision: block.outputRevision,
            fontSize: fontSize,
            isDark: isDark,
            value: TerminalColorPalette.attributedString(for: block.renderedLines, fontSize: fontSize, isDark: isDark)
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

// MARK: - Cached Attributed Output

private struct CachedTerminalOutput {
    let revision: UInt64
    let fontSize: CGFloat
    let isDark: Bool
    let value: AttributedString
}

// MARK: - Thin Overlay Scroll Indicator (avoids legacy NSScroller gutter)

private struct TerminalScrollMetrics: Equatable {
    let contentHeight: CGFloat
    let offsetY: CGFloat
}

private struct TerminalScrollMetricsKey: PreferenceKey {
    static let defaultValue = TerminalScrollMetrics(contentHeight: 0, offsetY: 0)
    static func reduce(value: inout TerminalScrollMetrics, nextValue: () -> TerminalScrollMetrics) {
        value = nextValue()
    }
}

private struct ThinScrollIndicator: View {
    let containerHeight: CGFloat
    let contentHeight: CGFloat
    let offsetY: CGFloat
    let isDark: Bool

    var body: some View {
        let scrollable = contentHeight > containerHeight + 2
        if scrollable && containerHeight > 16 {
            let verticalInset: CGFloat = 6
            let trackHeight = max(0, containerHeight - verticalInset * 2)
            let ratio = containerHeight / contentHeight
            let thumbHeight = max(24, min(trackHeight, trackHeight * ratio))
            let maxOffset = max(1, contentHeight - containerHeight)
            let progress = min(1, max(0, offsetY / maxOffset))
            let thumbY = verticalInset + (trackHeight - thumbHeight) * progress

            Capsule(style: .continuous)
                .fill(Color.primary.opacity(isDark ? 0.28 : 0.22))
                .frame(width: 3.5, height: thumbHeight)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 3)
                .offset(y: thumbY)
        }
    }
}
