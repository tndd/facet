import AppKit
import SwiftUI
import FacetCore

struct LauncherView: View {
    @ObservedObject var vm: LauncherViewModel
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var metrics: LauncherLayoutMetrics {
        LauncherLayoutMetrics(
            windowScale: vm.windowScale,
            widthScale: vm.widthScale,
            terminalWidth: vm.terminalWidth,
            terminalHeight: vm.terminalHeight
        )
    }
    private var s: CGFloat { metrics.scale }
    private var panelWidth: CGFloat { metrics.panelWidth }

    private var hasBodyContent: Bool {
        if vm.effectiveMode == .clipboard || vm.effectiveMode == .note || vm.effectiveMode == .terminal {
            return true
        }
        return !vm.results.isEmpty
    }

    private var dynamicListHeight: CGFloat {
        metrics.listHeight(resultCount: vm.results.count, maxVisibleResults: vm.maxVisibleResults)
    }

    var body: some View {
        let fillPanel = vm.effectiveMode == .terminal || vm.isMorphingFrame
        VStack(spacing: 0) {
            searchHeader

            if hasBodyContent {
                Divider().opacity(colorScheme == .dark ? 0.55 : 0.45)

                if vm.effectiveMode == .terminal {
                    TerminalModeView(
                        vm: vm,
                        session: vm.terminalSession,
                        scale: min(1.15, max(0.85, s / 1.2))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if vm.effectiveMode == .clipboard {
                    clipboardSplitBody
                } else if vm.effectiveMode == .note {
                    noteModeHintBar
                } else {
                    standardListBody
                }
            }
        }
        .frame(
            width: fillPanel ? nil : panelWidth,
            alignment: .top
        )
        .frame(
            maxWidth: fillPanel ? .infinity : nil,
            maxHeight: fillPanel ? .infinity : nil,
            alignment: .top
        )
        .background(
            ZStack {
                VisualEffectBackdrop()
                launcherBackdropTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: round(16 * s), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: round(16 * s), style: .continuous)
                .strokeBorder(
                    vm.effectiveMode == .all
                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
                        : headerAccent.opacity(colorScheme == .dark ? 0.52 : 0.45),
                    lineWidth: vm.effectiveMode == .all ? 0.75 : 1.25
                )
        )
        .onAppear {
            if !(vm.effectiveMode == .terminal && vm.terminalSession.isFullscreenTerminalActive) {
                searchFocused = true
            }
        }
        .onChange(of: vm.effectiveMode) { _, newMode in
            if !(newMode == .terminal && vm.terminalSession.isFullscreenTerminalActive) {
                searchFocused = true
                DispatchQueue.main.async {
                    searchFocused = true
                }
            }
        }
    }

    private var launcherBackdropTint: Color {
        let opacity = max(0.0, min(0.85, vm.backdropOpacity))
        if colorScheme == .dark {
            // Preserve the translucent glass material while darkening enough to keep text readable over bright backgrounds.
            return Color(red: 0.08, green: 0.08, blue: 0.10).opacity(opacity)
        } else {
            return Color.white.opacity(opacity)
        }
    }

    // MARK: - Search Header

    private var searchHeader: some View {
        HStack(alignment: (vm.effectiveMode == .note || vm.effectiveMode == .terminal) ? .top : .center, spacing: round(10 * s)) {
            if vm.effectiveMode == .note {
                ZStack {
                    RoundedRectangle(cornerRadius: round(7 * s), style: .continuous)
                        .fill(headerAccent.opacity(0.16))
                    Image(systemName: headerSymbol)
                        .font(.system(size: round(14 * s), weight: .semibold))
                        .foregroundStyle(headerAccent)
                }
                .frame(width: round(26 * s), height: round(26 * s))
                .padding(.top, round(1 * s))
            } else {
                Image(systemName: headerSymbol)
                    .font(.system(size: round(18 * s), weight: .medium))
                    .foregroundStyle(headerAccent)
                    .frame(width: round(24 * s))
                    .padding(.top, vm.effectiveMode == .terminal ? round(2 * s) : 0)
            }

            if vm.effectiveMode == .note {
                TextField(placeholderText, text: $vm.query, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(17 * s), weight: .regular))
                    .lineLimit(1...10)
                    .focused($searchFocused)
                    .disableAutocorrection(true)
                    .padding(.top, round(1 * s))
            } else if vm.effectiveMode == .terminal {
                TextField(placeholderText, text: $vm.query, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(17.5 * s), weight: .regular, design: .monospaced))
                    .lineLimit(1...4)
                    .focused($searchFocused)
                    .disableAutocorrection(true)
                    .disabled(vm.terminalSession.isFullscreenTerminalActive)
                    .opacity(vm.terminalSession.isFullscreenTerminalActive ? 0.45 : 1.0)
                    .padding(.top, round(1 * s))
            } else {
                TextField(placeholderText, text: $vm.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: round(20 * s), weight: .regular))
                    .focused($searchFocused)
                    .disableAutocorrection(true)
            }

            if vm.isSearchingFiles {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.78 * s)
            } else if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: round(14 * s)))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, (vm.effectiveMode == .note || vm.effectiveMode == .terminal) ? round(4 * s) : 0)
            }

            if let badge = modeHeaderBadge {
                Text(badge)
                    .font(.system(size: round(11 * s), weight: .semibold))
                    .foregroundStyle(headerAccent)
                    .padding(.horizontal, round(8 * s))
                    .padding(.vertical, round(3.5 * s))
                    .background(headerAccent.opacity(0.14), in: Capsule())
                    .fixedSize()
                    .padding(.top, vm.effectiveMode == .terminal ? round(2 * s) : 0)
            }
        }
        .padding(.horizontal, round(16 * s))
        .padding(.vertical, round(13 * s))
    }

    private var noteModeHintBar: some View {
        let detectedTags = NoteTagParser.extractTags(from: vm.query)
        return VStack(alignment: .leading, spacing: round(6 * s)) {
            if !detectedTags.isEmpty {
                HStack(spacing: round(5 * s)) {
                    Image(systemName: "tag")
                        .font(.system(size: round(9.5 * s), weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(detectedTags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: round(10 * s), weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .padding(.horizontal, round(6.5 * s))
                            .padding(.vertical, round(2 * s))
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    Spacer()
                }
            }

            HStack(spacing: round(10 * s)) {
                HStack(spacing: round(5 * s)) {
                    ForEach(NoteColor.allCases) { color in
                        let isSelected = vm.quickNoteColor == color
                        Button {
                            vm.quickNoteColor = color
                            searchFocused = true
                        } label: {
                            Circle()
                                .fill(color == .neutral ? Color.primary.opacity(0.22) : color.swatchColor)
                                .frame(width: round(10 * s), height: round(10 * s))
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            isSelected ? Color.primary.opacity(0.85) : Color.primary.opacity(0.16),
                                            lineWidth: isSelected ? 1.5 : 0.6
                                        )
                                )
                                .scaleEffect(isSelected ? 1.15 : 1.0)
                                .frame(width: round(15 * s), height: round(15 * s))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(color.label)
                    }
                }

                Spacer(minLength: round(6 * s))

                HStack(spacing: round(8 * s)) {
                    noteKeyHint(key: "#タグ", label: "分類")
                    noteKeyHint(key: "↩", label: "保存")
                    noteKeyHint(key: "⌘↩", label: "改行")
                    noteKeyHint(key: "Esc", label: "戻る")
                }
            }
        }
        .padding(.horizontal, round(16 * s))
        .padding(.vertical, round(8 * s))
    }

    private func noteKeyHint(key: String, label: String) -> some View {
        HStack(spacing: round(3.5 * s)) {
            Text(key)
                .font(.system(size: round(9.5 * s), weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, round(5 * s))
                .padding(.vertical, round(1.5 * s))
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: round(4 * s), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: round(4 * s), style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            Text(label)
                .font(.system(size: round(10 * s), weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private var headerSymbol: String {
        switch vm.effectiveMode {
        case .all:       return "magnifyingglass"
        case .files:     return "doc.text.magnifyingglass"
        case .clipboard: return "doc.on.clipboard"
        case .note:      return "square.and.pencil"
        case .terminal:  return "terminal.fill"
        }
    }

    private var headerAccent: Color {
        switch vm.effectiveMode {
        case .all:       return .accentColor
        case .files:     return .orange
        case .clipboard: return .teal
        case .terminal:  return Color(red: 0.24, green: 0.78, blue: 0.68)
        case .note:
            return vm.quickNoteColor == .neutral
                ? Color(red: 0.94, green: 0.72, blue: 0.14)
                : vm.quickNoteColor.swatchColor
        }
    }

    private var modeHeaderBadge: String? {
        switch vm.effectiveMode {
        case .files:     return "ドキュメント"
        case .clipboard: return "クリップボード"
        case .terminal:  return "ターミナル"
        case .all, .note: return nil
        }
    }

    private var placeholderText: String {
        switch vm.effectiveMode {
        case .all:       return "アプリを検索"
        case .files:     return "ドキュメントを検索"
        case .clipboard: return "クリップボードを検索"
        case .note:      return "メモを入力…（#タグ で分類）"
        case .terminal:
            if vm.terminalSession.isFullscreenTerminalActive {
                return "フルスクリーン TUI 実行中（キー入力は下の端末へ送信）"
            }
            return vm.terminalSession.isCommandRunning ? "標準入力を送信…" : "コマンドを入力…"
        }
    }

    // MARK: - Standard Results List (Apps / Commands / Files)

    private var standardListBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: round(2 * s)) {
                    ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, item in
                        LauncherRowView(
                            item: item,
                            icon: vm.icon(for: item),
                            index: idx,
                            isSelected: idx == vm.selectedIndex,
                            showRevealInFinder: vm.isCommandHeld && idx == vm.selectedIndex && item.canRevealInFinder,
                            accent: headerAccent,
                            scale: s
                        )
                        .id(item.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.activate(index: idx)
                        }
                    }
                }
                .padding(.horizontal, round(8 * s))
                .padding(.vertical, round(6 * s))
            }
            .onChange(of: vm.selectedIndex) { _, newIdx in
                if vm.results.indices.contains(newIdx) {
                    proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                }
            }
        }
        .frame(height: dynamicListHeight)
    }

    // MARK: - Clipboard Split View (List + Full Text Preview)

    private var clipboardSplitBody: some View {
        Group {
            if vm.results.isEmpty {
                emptyStateView
            } else {
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: round(2 * s)) {
                                ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, item in
                                    LauncherRowView(
                                        item: item,
                                        icon: vm.icon(for: item),
                                        index: idx,
                                        isSelected: idx == vm.selectedIndex,
                                        compact: true,
                                        accent: headerAccent,
                                        scale: s
                                    )
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        vm.selectedIndex = idx
                                    }
                                    .onTapGesture(count: 2) {
                                        vm.activate(index: idx)
                                    }
                                }
                            }
                            .padding(round(6 * s))
                        }
                        .onChange(of: vm.selectedIndex) { _, newIdx in
                            if vm.results.indices.contains(newIdx) {
                                proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                            }
                        }
                    }
                    .frame(width: round(panelWidth * 0.47))

                    Divider().opacity(colorScheme == .dark ? 0.55 : 0.45)

                    clipboardPreviewPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: metrics.clipboardBodyHeight)
            }
        }
    }

    @ViewBuilder
    private var clipboardPreviewPane: some View {
        if let selected = vm.selectedResult, case .clipboard(let entry) = selected {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    Text(entry.text)
                        .font(.system(size: round(12.5 * s), design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(round(12 * s))
                }
                Divider().opacity(0.35)
                HStack(spacing: round(8 * s)) {
                    if let app = entry.sourceAppName {
                        HStack(spacing: round(5 * s)) {
                            if let nsImage = vm.icon(for: selected) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: round(14 * s), height: round(14 * s))
                            } else {
                                Image(systemName: "app.dashed")
                                    .font(.system(size: round(11 * s)))
                                    .foregroundStyle(.secondary)
                            }
                            Text(app)
                                .font(.system(size: round(11 * s)))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Text("\(entry.characterCount)文字 · \(entry.lineCount)行")
                        .font(.system(size: round(10.5 * s), design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button {
                        vm.copyClipboardEntry(entry)
                    } label: {
                        let copied = vm.copiedEntryID == entry.id
                        HStack(spacing: round(3.5 * s)) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: round(10 * s), weight: .semibold))
                            Text(copied ? "コピー済" : "コピー")
                                .font(.system(size: round(10.5 * s), weight: .medium))
                        }
                        .foregroundStyle(copied ? Color.teal : Color.primary.opacity(0.85))
                        .padding(.horizontal, round(7 * s))
                        .padding(.vertical, round(3 * s))
                        .background(
                            (copied ? Color.teal.opacity(0.16) : Color.primary.opacity(0.08)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .help("クリップボードにコピー")
                }
                .padding(.horizontal, round(12 * s))
                .padding(.vertical, round(8 * s))
            }
        } else {
            VStack {
                Text("項目を選択すると全文プレビューを表示します")
                    .font(.system(size: round(12 * s)))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        let isStoreEmpty = vm.clipboardMonitor.store.entries.isEmpty
        return VStack(spacing: round(6 * s)) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: round(24 * s)))
                .foregroundStyle(.secondary)
            Text(isStoreEmpty ? "クリップボードはまだ空です" : "一致するクリップボード項目がありません")
                .font(.system(size: round(13 * s), weight: .medium))
                .foregroundStyle(.primary.opacity(0.88))
            Text("テキストをコピー（⌘C）すると自動でここに蓄積されます")
                .font(.system(size: round(11 * s)))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: round(280 * s))
    }

}

// MARK: - Result Row

private struct LauncherRowView: View {
    let item: LauncherResultKind
    let icon: NSImage?
    let index: Int
    let isSelected: Bool
    var compact: Bool = false
    var showRevealInFinder: Bool = false
    var accent: Color = .accentColor
    var scale: CGFloat = 1.0

    var body: some View {
        HStack(spacing: round(10 * scale)) {
            rowIcon
                .frame(width: round((compact ? 24 : 32) * scale), height: round((compact ? 24 : 32) * scale))

            VStack(alignment: .leading, spacing: round(1.5 * scale)) {
                Text(item.title)
                    .font(.system(size: round((compact ? 13 : 15) * scale), weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(showRevealInFinder ? "Finder で開く" : item.subtitle)
                    .font(.system(size: round((compact ? 9.5 : 9.5) * scale), weight: showRevealInFinder ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.86) : (showRevealInFinder ? accent : Color.secondary.opacity(0.92)))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: round(6 * scale))

            if let badge = item.badgeText {
                Text(badge)
                    .font(.system(size: round(10 * scale), weight: .medium))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.94) : Color.secondary)
                    .padding(.horizontal, round(6 * scale))
                    .padding(.vertical, round(2 * scale))
                    .background(
                        isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
            }

            if !compact && index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: round(10.5 * scale), weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.88) : Color.secondary.opacity(0.82))
                    .frame(minWidth: round(24 * scale), alignment: .trailing)
            }
        }
        .padding(.horizontal, round(10 * scale))
        .padding(.vertical, round((compact ? 6 : 7) * scale))
        .background(
            isSelected
                ? RoundedRectangle(cornerRadius: round(9 * scale), style: .continuous)
                    .fill(accent)
                : nil
        )
    }

    @ViewBuilder
    private var rowIcon: some View {
        if let nsImage = icon {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else if case .command(let cmd) = item {
            ZStack {
                RoundedRectangle(cornerRadius: round(7 * scale), style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.22) : cmd.tint.opacity(0.18))
                Image(systemName: cmd.symbol)
                    .font(.system(size: round(14 * scale), weight: .semibold))
                    .foregroundStyle(isSelected ? .white : cmd.tint)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: round(6 * scale), style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.20) : Color.teal.opacity(0.15))
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: round(12 * scale), weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .teal)
            }
        }
    }
}

// MARK: - Translucent Native Material Backdrop

private struct VisualEffectBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
