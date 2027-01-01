import AppKit
import FacetCore
import SwiftUI

// MARK: - Isolated Scroll Pane (prevents scrollMetrics & query keystroke re-renders from cascading)

struct TerminalBlocksScrollPane: View {
    let blocks: [TerminalBlockModel]
    let isCommandRunning: Bool
    let scale: CGFloat
    let fontSize: CGFloat
    let isDark: Bool
    let accent: Color
    let copiedBlockID: UUID?
    let onCopy: (TerminalBlockModel) -> Void
    let onRerun: (String) -> Void
    let onToggleCollapse: (UUID) -> Void

    @State private var scrollMetrics = TerminalScrollMetrics(contentHeight: 0, offsetY: 0)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: round(9 * scale)) {
                    Color.clear
                        .frame(height: 0)
                        .id("terminal-top-anchor")

                    ForEach(blocks.reversed()) { block in
                        TerminalBlockCard(
                            block: block,
                            scale: scale,
                            fontSize: fontSize,
                            isDark: isDark,
                            accent: accent,
                            isCopied: copiedBlockID == block.id,
                            onCopy: { onCopy(block) },
                            onRerun: { onRerun(block.command) },
                            onToggleCollapse: { onToggleCollapse(block.id) }
                        )
                        .equatable()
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
                if abs(metrics.contentHeight - scrollMetrics.contentHeight) > 0.5
                    || abs(metrics.offsetY - scrollMetrics.offsetY) > 0.5 {
                    scrollMetrics = metrics
                }
            }
            .onChange(of: blocks.count) { _, _ in
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo("terminal-top-anchor", anchor: .top)
                }
            }
        }
    }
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
