import AppKit
import SwiftUI
import FacetCore

struct LauncherView: View {
    @ObservedObject var vm: LauncherViewModel
    let isStaging: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider().opacity(0.45)

            if vm.effectiveMode == .clipboard {
                clipboardSplitBody
            } else {
                standardListBody
            }

            Divider().opacity(0.45)
            footerBar
        }
        .frame(width: 660)
        .background(VisualEffectBackdrop())
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .onAppear {
            searchFocused = true
        }
    }

    // MARK: - Search Header

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: headerSymbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(headerAccent)
                .frame(width: 24)

            TextField(placeholderText, text: $vm.query)
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .regular))
                .focused($searchFocused)
                .disableAutocorrection(true)

            if vm.isSearchingFiles {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.78)
            } else if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            modePillBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var modePillBar: some View {
        HStack(spacing: 3) {
            modePill("すべて", mode: .all)
            modePill("ファイル", mode: .files)
            modePill("履歴", mode: .clipboard)
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func modePill(_ label: String, mode: LauncherSearchMode) -> some View {
        let active = (vm.effectiveMode == mode)
        return Button {
            vm.activeTab = mode
            searchFocused = true
        } label: {
            Text(label)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    active
                        ? RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
                            .shadow(color: .black.opacity(0.08), radius: 1, x: 0, y: 0.5)
                        : nil
                )
        }
        .buttonStyle(.plain)
    }

    private var headerSymbol: String {
        switch vm.effectiveMode {
        case .all:       return "magnifyingglass"
        case .files:     return "doc.text.magnifyingglass"
        case .clipboard: return "doc.on.clipboard"
        }
    }

    private var headerAccent: Color {
        switch vm.effectiveMode {
        case .all:       return .accentColor
        case .files:     return .blue
        case .clipboard: return .teal
        }
    }

    private var placeholderText: String {
        switch vm.effectiveMode {
        case .all:       return "アプリを検索…（' でファイル、cb で履歴）"
        case .files:     return "ファイル名を入力して Spotlight 検索…"
        case .clipboard: return "クリップボード履歴を絞り込み…"
        }
    }

    // MARK: - Standard Results List (Apps / Commands / Files)

    private var standardListBody: some View {
        Group {
            if vm.results.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, item in
                                LauncherRowView(
                                    item: item,
                                    icon: vm.icon(for: item),
                                    index: idx,
                                    isSelected: idx == vm.selectedIndex
                                )
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.activate(index: idx)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: vm.selectedIndex) { _, newIdx in
                        if vm.results.indices.contains(newIdx) {
                            proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                        }
                    }
                }
                .frame(height: 320)
            }
        }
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
                            LazyVStack(spacing: 2) {
                                ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, item in
                                    LauncherRowView(
                                        item: item,
                                        icon: vm.icon(for: item),
                                        index: idx,
                                        isSelected: idx == vm.selectedIndex,
                                        compact: true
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
                            .padding(6)
                        }
                        .onChange(of: vm.selectedIndex) { _, newIdx in
                            if vm.results.indices.contains(newIdx) {
                                proxy.scrollTo(vm.results[newIdx].id, anchor: .center)
                            }
                        }
                    }
                    .frame(width: 310)

                    Divider().opacity(0.45)

                    clipboardPreviewPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: 320)
            }
        }
    }

    @ViewBuilder
    private var clipboardPreviewPane: some View {
        if let selected = vm.selectedResult, case .clipboard(let entry) = selected {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    Text(entry.text)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                Divider().opacity(0.35)
                HStack(spacing: 8) {
                    if let app = entry.sourceAppName {
                        Label(app, systemImage: "app.dashed")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("\(entry.characterCount)文字 · \(entry.lineCount)行")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        } else {
            VStack {
                Text("項目を選択すると全文プレビューを表示します")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 6) {
            Image(systemName: emptySymbol)
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text(emptyTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(emptySubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
    }

    private var emptySymbol: String {
        switch vm.effectiveMode {
        case .all:       return "magnifyingglass"
        case .files:     return "doc.text.magnifyingglass"
        case .clipboard: return "doc.on.clipboard"
        }
    }

    private var emptyTitle: String {
        switch vm.effectiveMode {
        case .all:
            return vm.isSearchingFiles ? "Spotlight でファイルを検索中…" : "一致する項目がありません"
        case .files:
            if vm.isSearchingFiles { return "Spotlight で検索中…" }
            return vm.query.trimmingCharacters(in: .whitespaces).count < 2
                ? "2文字以上でファイル検索を開始します"
                : "一致するファイルが見つかりませんでした"
        case .clipboard:
            return vm.clipboardMonitor.store.entries.isEmpty
                ? "クリップボード履歴はまだありません"
                : "一致する履歴がありません"
        }
    }

    private var emptySubtitle: String {
        switch vm.effectiveMode {
        case .all:       return "先頭に ' を付けるとファイル検索、cb でクリップボード履歴へ切替"
        case .files:     return "ホーム配下（~/Library 除く）を OS の Spotlight 索引から省電力検索"
        case .clipboard: return "テキストをコピー（⌘C）すると自動でここに蓄積されます"
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            keyHint("↩", vm.effectiveMode == .clipboard ? "ペースト" : "開く")
            if vm.effectiveMode == .clipboard {
                keyHint("⌘↩", "コピーのみ")
                keyHint("⌘⌫", "削除")
            } else {
                keyHint("⌘↩", "Finderで表示")
            }
            keyHint("Tab", "モード切替")
            keyHint("esc", "閉じる")

            Spacer()

            if isStaging {
                Text("STAGING")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.indigo.opacity(0.14), in: Capsule())
            }

            if vm.effectiveMode != .files && vm.lastSearchDurationUs > 0 {
                Text(String(format: "%.2f ms", vm.lastSearchDurationUs / 1000.0))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Result Row

private struct LauncherRowView: View {
    let item: LauncherResultKind
    let icon: NSImage?
    let index: Int
    let isSelected: Bool
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            rowIcon
                .frame(width: compact ? 24 : 30, height: compact ? 24 : 30)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.title)
                    .font(.system(size: compact ? 12.5 : 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(item.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.78) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            if let badge = item.badgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
            }

            if !compact && index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary.opacity(0.65))
                    .frame(minWidth: 24, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 6 : 7)
        .background(
            isSelected
                ? RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor)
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
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.22) : cmd.tint.opacity(0.18))
                Image(systemName: cmd.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : cmd.tint)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.20) : Color.teal.opacity(0.15))
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 12, weight: .semibold))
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
