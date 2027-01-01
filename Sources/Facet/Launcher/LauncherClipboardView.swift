import AppKit
import SwiftUI
import FacetCore

/// クリップボード履歴の一覧と、選んだ項目の全文プレビュー。
struct LauncherClipboardView: View {
    @ObservedObject var vm: LauncherViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var metrics: LauncherLayoutMetrics { vm.layoutMetrics }
    private var s: CGFloat { metrics.scale }

    var body: some View {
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
                                        accent: vm.modeAccent,
                                        scale: s
                                    )
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        vm.activate(index: idx)
                                    }
                                    .onTapGesture {
                                        vm.selectedIndex = idx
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
                    .frame(width: round(metrics.panelWidth * 0.47))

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
